// Copyright 2026 The Cobalt Authors. All Rights Reserved.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

#import "starboard/tvos/shared/media/display_criteria_controller.h"

#import <AVKit/AVKit.h>
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <map>
#include <mutex>
#include <optional>
#include <set>

#include "base/apple/foundation_util.h"
#include "starboard/common/check_op.h"
#include "starboard/common/log.h"
#include "starboard/common/size.h"
#include "starboard/common/time.h"
#import "starboard/tvos/shared/defines.h"
#include "starboard/tvos/shared/media/display_criteria_policy.h"

// Serves a one line HLS master playlist so that AVURLAsset can produce the
// AVDisplayCriteria for a given video range. There is no public API to build
// an AVDisplayCriteria directly.
@interface SBAVAssetResourceLoaderDelegate
    : NSObject <AVAssetResourceLoaderDelegate> {
  NSString* content_;
}

- (instancetype)initWithVideoRange:(NSString*)video_range
                         frameRate:(int)frame_rate;

@end

@implementation SBAVAssetResourceLoaderDelegate

static NSString* kDummyMasterPlaylistUrl = @"cobalt://dummy_master.m3u8";

// Valid BANDWIDTH, VIDEO-RANGE, CODECS and FRAME-RATE are required for AVAsset
// to return a valid |preferredDisplayCriteria|. As long as these values are
// valid, they don't have any other effect on AVDisplayCriteria, so it's ok to
// use any valid value here.
static NSString* kDummyMasterPlaylistFormatString =
    @"#EXTM3U\n"
    @"#EXT-X-STREAM-INF:BANDWIDTH=29999999,VIDEO-RANGE=%@,CODECS=\"hvc1.2.4."
    @"L150.B0\",FRAME-RATE=%d\n"
    @"cobalt://dummy_video.m3u8r";

- (instancetype)initWithVideoRange:(NSString*)video_range
                         frameRate:(int)frame_rate {
  self = [super init];
  if (self) {
    content_ = [NSString stringWithFormat:kDummyMasterPlaylistFormatString,
                                          video_range, frame_rate];
  }
  return self;
}

- (BOOL)resourceLoader:(AVAssetResourceLoader*)resourceLoader
    shouldWaitForLoadingOfRequestedResource:
        (AVAssetResourceLoadingRequest*)loadingRequest {
  [loadingRequest.dataRequest
      respondWithData:[content_ dataUsingEncoding:NSUTF8StringEncoding]];
  [loadingRequest finishLoading];
  return YES;
}

@end

namespace starboard {
namespace {

// From Apple doc and our experiments, frame rate 1 is the default value and
// won't make tvOS change the refresh rate.
constexpr int kDisplayCriteriaDefaultFrameRate = 1;

DisplayDynamicRange GetDynamicRange(SbMediaTransferId transfer_id) {
  switch (transfer_id) {
    case kSbMediaTransferIdBt709:
    case kSbMediaTransferIdUnspecified:
    case kSbMediaTransferIdSmpte170M:
    case kSbMediaTransferIdSmpte240M:
      return DisplayDynamicRange::kSdr;
    case kSbMediaTransferId10BitBt2020:
    case kSbMediaTransferId12BitBt2020:
    case kSbMediaTransferIdSmpteSt2084:
      return DisplayDynamicRange::kPq;
    case kSbMediaTransferIdAribStdB67:
      return DisplayDynamicRange::kHlg;
    case kSbMediaTransferIdLinear:
    case kSbMediaTransferIdGamma22:
    case kSbMediaTransferIdGamma24:
    case kSbMediaTransferIdGamma28:
    case kSbMediaTransferIdIec6196621:
    case kSbMediaTransferIdReserved0:
    case kSbMediaTransferIdReserved:
    case kSbMediaTransferIdCustom:
    case kSbMediaTransferIdUnknown:
    case kSbMediaTransferIdLog:
    case kSbMediaTransferIdLogSqrt:
    case kSbMediaTransferIdIec6196624:
    case kSbMediaTransferIdBt1361Ecg:
    case kSbMediaTransferIdSmpteSt2084NonHdr:
    case kSbMediaTransferIdSmpteSt4281:
      SB_NOTREACHED();
      break;
  }
  // SDR is the default mode of the display, so it is the least disruptive
  // choice for content that should not reach the player in the first place.
  return DisplayDynamicRange::kSdr;
}

// The VIDEO-RANGE attribute of an HLS playlist, also used in logs.
const char* GetRangeName(DisplayDynamicRange range) {
  switch (range) {
    case DisplayDynamicRange::kSdr:
      return "SDR";
    case DisplayDynamicRange::kPq:
      return "PQ";
    case DisplayDynamicRange::kHlg:
      return "HLG";
  }
  SB_NOTREACHED();
  return "SDR";
}

UIWindow* GetPlatformWindow() {
  // This function calls UIKit code that may only be invoked from the UI thread.
  SB_DCHECK(NSThread.isMainThread);
  NSSet<UIScene*>* connected_scenes =
      UIApplication.sharedApplication.connectedScenes;
  if (connected_scenes.count == 0) {
    return nil;
  }
  // We don't expect multiple scenes on tvOS. This will assert if that
  // assumption is violated.
  SB_CHECK_EQ(connected_scenes.count, 1U);
  UIWindowScene* scene =
      base::apple::ObjCCastStrict<UIWindowScene>(connected_scenes.anyObject);
  return scene.keyWindow;
}

AVDisplayManager* GetDisplayManager() {
  SB_DCHECK(NSThread.isMainThread);
  return GetPlatformWindow().avDisplayManager;
}

Size GetScreenSizeInPixels() {
  SB_DCHECK(NSThread.isMainThread);
  UIScreen* screen = UIScreen.mainScreen;
  const CGFloat scale = screen.scale;
  return Size(static_cast<int>(std::lround(screen.bounds.size.width * scale)),
              static_cast<int>(std::lround(screen.bounds.size.height * scale)));
}

}  // namespace

class DisplayCriteriaController::Impl {
 public:
  Impl();

  Impl(const Impl&) = delete;
  Impl& operator=(const Impl&) = delete;

  int AddPlayer(SbMediaTransferId transfer_id);
  void SetPlayerBounds(int player_id, const Rect& bounds);
  void RemovePlayer(int player_id);

 private:
  // Builds the AVDisplayCriteria for |range| once per process. Runs on the
  // calling (non main) thread.
  void EnsureCriteriaBuilt(DisplayDynamicRange range);
  AVDisplayCriteria* GetCachedCriteria(DisplayDynamicRange range);

  // The following methods run on the main thread only.
  // Returns the current time, after giving the policy the current screen
  // size. Called first by every main thread entry point.
  int64_t BeginUpdate();
  void OnPlayerCreated(int player_id, DisplayDynamicRange range);
  void OnPlayerBoundsChanged(int player_id, const Rect& bounds);
  void OnPlayerDestroyed(int player_id);
  void OnNotification(const char* reason);
  // Asks the policy for the desired range and makes the display manager
  // match it, then schedules the next deadline.
  void Reconcile(int64_t now_us);
  void ApplyDesiredRange(std::optional<DisplayDynamicRange> desired);
  void ScheduleNextReconcile(int64_t now_us);
  void OnTimer(uint64_t generation);

  std::atomic_int next_player_id_{1};

  std::mutex criteria_mutex_;
  // Guarded by |criteria_mutex_|.
  std::map<DisplayDynamicRange, AVDisplayCriteria*> criteria_;

  // Main thread only.
  // The screen size is set by BeginUpdate() on the main thread.
  DisplayCriteriaPolicy policy_{Size()};
  // Whether each live player covers the screen, so that bounds are only
  // logged when that changes.
  std::map<int, bool> covers_screen_;
  // Incremented every time a timer is scheduled, so that only the latest
  // timer reconciles.
  uint64_t timer_generation_ = 0;
  // Ranges whose missing criteria have already been logged.
  std::set<DisplayDynamicRange> missing_criteria_logged_;
};

// static
DisplayCriteriaController* DisplayCriteriaController::GetInstance() {
  // Intentionally leaked, with its Impl: blocks posted to the main queue
  // refer to the Impl and may run at any time, including during shutdown.
  static DisplayCriteriaController* instance = new DisplayCriteriaController();
  return instance;
}

DisplayCriteriaController::DisplayCriteriaController() : impl_(new Impl()) {}

int DisplayCriteriaController::AddPlayer(SbMediaTransferId transfer_id) {
  return impl_->AddPlayer(transfer_id);
}

void DisplayCriteriaController::SetPlayerBounds(int player_id,
                                                const Rect& bounds) {
  impl_->SetPlayerBounds(player_id, bounds);
}

void DisplayCriteriaController::RemovePlayer(int player_id) {
  impl_->RemovePlayer(player_id);
}

DisplayCriteriaController::Impl::Impl() {
  // The observers are never removed: the controller lives as long as the
  // process. Every notification only triggers a reconcile on the main thread.
  NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
  NSOperationQueue* main_queue = NSOperationQueue.mainQueue;
  // DidEnterBackground rather than WillResignActive, which also fires for
  // overlays such as Control Center that do not leave the app.
  [center addObserverForName:UIApplicationDidEnterBackgroundNotification
                      object:nil
                       queue:main_queue
                  usingBlock:^(NSNotification* notification) {
                    OnNotification("app entered background");
                  }];
  // WillEnterForeground is posted while the app is still in the background
  // state, so the app is only treated as foreground once it is active.
  [center addObserverForName:UIApplicationDidBecomeActiveNotification
                      object:nil
                       queue:main_queue
                  usingBlock:^(NSNotification* notification) {
                    OnNotification("app became active");
                  }];
  [center
      addObserverForName:AVDisplayManagerModeSwitchSettingsChangedNotification
                  object:nil
                   queue:main_queue
              usingBlock:^(NSNotification* notification) {
                OnNotification("display mode switch settings changed");
              }];
}

int DisplayCriteriaController::Impl::AddPlayer(SbMediaTransferId transfer_id) {
  const int player_id = next_player_id_++;
  const DisplayDynamicRange range = GetDynamicRange(transfer_id);

  // Building the criteria waits for the main thread, so it is done here, on
  // the player's thread, before the player can ask for them to be applied.
  EnsureCriteriaBuilt(range);

  dispatch_async(dispatch_get_main_queue(), ^{
    OnPlayerCreated(player_id, range);
  });
  return player_id;
}

void DisplayCriteriaController::Impl::SetPlayerBounds(int player_id,
                                                      const Rect& bounds) {
  dispatch_async(dispatch_get_main_queue(), ^{
    OnPlayerBoundsChanged(player_id, bounds);
  });
}

void DisplayCriteriaController::Impl::RemovePlayer(int player_id) {
  dispatch_async(dispatch_get_main_queue(), ^{
    OnPlayerDestroyed(player_id);
  });
}

void DisplayCriteriaController::Impl::EnsureCriteriaBuilt(
    DisplayDynamicRange range) {
  // The resource loader delegate below runs on the main queue, so building
  // the criteria on the main thread would deadlock.
  {
    std::lock_guard<std::mutex> lock(criteria_mutex_);
    if (criteria_.count(range)) {
      return;
    }
  }

  if (NSThread.isMainThread) {
    SB_LOG(ERROR) << "Display criteria for " << GetRangeName(range)
                  << " not built: called on the main thread.";
    return;
  }

  // The criteria are built even when display criteria matching is off: tvOS
  // ignores them in that case, and they are ready if the user turns it on.

  // |criteria_mutex_| is deliberately not held here: the main thread takes it
  // in GetCachedCriteria() while this thread waits for the main thread. Two
  // players may build the same range concurrently, which is harmless.
  NSURL* url = [NSURL URLWithString:kDummyMasterPlaylistUrl];
  // TODO: Support frame rate match if needed. Currently we use default value,
  // so that tvOS won't change display frame rate.
  // The resource loader holds its delegate weakly, so |delegate| must stay
  // alive until the criteria below are read. Without this, ARC may release
  // it right after setDelegate:queue:, its last use.
  NS_VALID_UNTIL_END_OF_SCOPE SBAVAssetResourceLoaderDelegate* delegate =
      [[SBAVAssetResourceLoaderDelegate alloc]
          initWithVideoRange:@(GetRangeName(range))
                   frameRate:kDisplayCriteriaDefaultFrameRate];
  AVURLAsset* asset = [AVURLAsset assetWithURL:url];
  [asset.resourceLoader setDelegate:delegate queue:dispatch_get_main_queue()];
  // Note that any sync inquiry of AVAsset which may trigger resource loader
  // delegate cannot be performed on the resource loader's queue thread.
  // Otherwise, it will cause deadlock.
  AVDisplayCriteria* criteria = asset.preferredDisplayCriteria;
  if (!criteria) {
    SB_LOG(ERROR) << "Failed to build display criteria for "
                  << GetRangeName(range) << ".";
    return;
  }

  SB_LOG(INFO) << "Display criteria: built criteria for " << GetRangeName(range)
               << ".";
  std::lock_guard<std::mutex> lock(criteria_mutex_);
  criteria_.emplace(range, criteria);
}

AVDisplayCriteria* DisplayCriteriaController::Impl::GetCachedCriteria(
    DisplayDynamicRange range) {
  std::lock_guard<std::mutex> lock(criteria_mutex_);
  auto it = criteria_.find(range);
  return it == criteria_.end() ? nil : it->second;
}

int64_t DisplayCriteriaController::Impl::BeginUpdate() {
  SB_DCHECK(NSThread.isMainThread);
  const int64_t now_us = CurrentMonotonicTime();
  const Size screen_size = GetScreenSizeInPixels();
  if (policy_.SetScreenSize(screen_size, now_us)) {
    SB_LOG(INFO) << "Display criteria: screen size is " << screen_size
                 << " pixels.";
  }
  return now_us;
}

void DisplayCriteriaController::Impl::OnPlayerCreated(
    int player_id,
    DisplayDynamicRange range) {
  SB_DCHECK(NSThread.isMainThread);
  const int64_t now_us = BeginUpdate();
  SB_LOG(INFO) << "Display criteria: player " << player_id << " created with "
               << GetRangeName(range) << ".";
  policy_.OnPlayerCreated(player_id, range);
  Reconcile(now_us);
}

void DisplayCriteriaController::Impl::OnPlayerBoundsChanged(
    int player_id,
    const Rect& bounds) {
  SB_DCHECK(NSThread.isMainThread);
  const int64_t now_us = BeginUpdate();

  // Resize animations change the bounds every frame, so only the first bounds
  // and changes to whether the player covers the screen are logged.
  const bool covers_screen = policy_.CoversScreen(bounds);
  auto it = covers_screen_.find(player_id);
  if (it == covers_screen_.end() || it->second != covers_screen) {
    SB_LOG(INFO) << "Display criteria: player " << player_id << " bounds "
                 << bounds << ", "
                 << (covers_screen ? "full screen" : "not full screen") << ".";
    covers_screen_[player_id] = covers_screen;
  }

  policy_.OnPlayerBoundsChanged(player_id, bounds, now_us);
  Reconcile(now_us);
}

void DisplayCriteriaController::Impl::OnPlayerDestroyed(int player_id) {
  SB_DCHECK(NSThread.isMainThread);
  const int64_t now_us = BeginUpdate();
  SB_LOG(INFO) << "Display criteria: player " << player_id << " destroyed.";
  covers_screen_.erase(player_id);
  policy_.OnPlayerDestroyed(player_id, now_us);
  Reconcile(now_us);
}

void DisplayCriteriaController::Impl::OnNotification(const char* reason) {
  SB_DCHECK(NSThread.isMainThread);
  const int64_t now_us = BeginUpdate();
  SB_LOG(INFO) << "Display criteria: " << reason << ".";
  Reconcile(now_us);
}

void DisplayCriteriaController::Impl::Reconcile(int64_t now_us) {
  SB_DCHECK(NSThread.isMainThread);
  // The application state is the source of truth: blocks posted by players
  // can run after the app went to the background but before the
  // notification is delivered.
  policy_.SetBackgrounded(UIApplication.sharedApplication.applicationState ==
                              UIApplicationStateBackground,
                          now_us);

  const std::optional<DisplayDynamicRange> desired =
      policy_.GetDesiredRange(now_us);
  ApplyDesiredRange(desired);
  ScheduleNextReconcile(now_us);
}

void DisplayCriteriaController::Impl::ApplyDesiredRange(
    std::optional<DisplayDynamicRange> desired) {
  SB_DCHECK(NSThread.isMainThread);
  AVDisplayManager* manager = GetDisplayManager();
  if (!manager) {
    // There is no key window yet. The next player event, timer or app
    // notification reconciles again.
    return;
  }

  AVDisplayCriteria* criteria = nil;
  if (desired) {
    criteria = GetCachedCriteria(*desired);
    if (!criteria) {
      // Without criteria for the content, the display goes back to its
      // default mode rather than keeping the mode of earlier content, as it
      // did before this controller existed. Logged once per range:
      // reconciles happen on every resize frame.
      if (missing_criteria_logged_.insert(*desired).second) {
        SB_LOG(WARNING) << "Display criteria: no criteria built for "
                        << GetRangeName(*desired)
                        << ", using the default mode.";
      }
      desired.reset();
    }
  }
  // AVDisplayCriteria is immutable, so the copy kept by the manager is
  // currently the same object. isEqual: also covers a tvOS version whose
  // copy returns a distinct but equal object, and == covers nil.
  AVDisplayCriteria* current = manager.preferredDisplayCriteria;
  if (current == criteria || [current isEqual:criteria]) {
    return;
  }

  const BOOL was_switching = manager.isDisplayModeSwitchInProgress;
  manager.preferredDisplayCriteria = criteria;
  if (desired) {
    SB_LOG(INFO) << "Display criteria: applied " << GetRangeName(*desired)
                 << " for player " << policy_.GetDecidingPlayerId().value_or(-1)
                 << ", matching enabled "
                 << (manager.isDisplayCriteriaMatchingEnabled ? "YES" : "NO")
                 << ", mode switch in progress "
                 << (was_switching ? "YES" : "NO") << ".";
  } else {
    SB_LOG(INFO) << "Display criteria: cleared, mode switch in progress "
                 << (was_switching ? "YES" : "NO") << ".";
  }
}

void DisplayCriteriaController::Impl::ScheduleNextReconcile(int64_t now_us) {
  SB_DCHECK(NSThread.isMainThread);
  // Every call supersedes the previous timer, which then does nothing when it
  // fires. This also cancels pending timers when the app goes to the
  // background, where the policy has no deadline.
  const uint64_t generation = ++timer_generation_;
  const std::optional<int64_t> deadline_us = policy_.GetNextDeadline();
  if (!deadline_us) {
    return;
  }
  const int64_t delay_us = std::max<int64_t>(*deadline_us - now_us, 0);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delay_us * NSEC_PER_USEC),
                 dispatch_get_main_queue(), ^{
                   OnTimer(generation);
                 });
}

void DisplayCriteriaController::Impl::OnTimer(uint64_t generation) {
  SB_DCHECK(NSThread.isMainThread);
  if (generation != timer_generation_) {
    return;
  }
  const int64_t now_us = BeginUpdate();
  Reconcile(now_us);
}

}  // namespace starboard

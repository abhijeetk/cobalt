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

#import <AVFoundation/AVFoundation.h>
#import <Foundation/Foundation.h>

#include <string>

#include "starboard/common/log.h"
#include "starboard/common/paths.h"
#include "starboard/common/queue.h"
#include "starboard/common/time.h"
#include "starboard/player.h"
#include "starboard/testing/test_runner.h"
#import "starboard/tvos/shared/media/application_player.h"
#import "starboard/tvos/shared/media/player_manager.h"
#include "starboard/tvos/shared/media/url_player.h"
#import "starboard/tvos/shared/starboard_application.h"
#include "testing/gtest/include/gtest/gtest.h"

// AVPlayerItem.h: "NSNotifications posted by AVPlayerItem may be posted on a
// different thread from the one on which the observer was registered." These
// tests post the notifications the URL player observes from a background
// queue, the way AVFoundation is allowed to, and check that the player state
// they change is still updated and reported on the main thread, where the
// rest of the URL player state is written.

namespace nplb {
namespace {

// Bundled by //starboard/nplb:url_player_test_data.
const char kFixturePath[] = "test/starboard/nplb/url_player/bear-1280x720.mp4";
// Microseconds.
constexpr int64_t kPrepareTimeout = 10'000'000;  // 10s
constexpr int64_t kStateTimeout = 5'000'000;     // 5s

class SbUrlPlayerItemNotificationTest : public ::testing::Test {
 protected:
  struct StatusEvent {
    bool valid = false;
    SbPlayerState state = kSbPlayerStateInitialized;
    int ticket = SB_PLAYER_INITIAL_TICKET;
    bool on_main_thread = false;
  };

  void TearDown() override {
    if (SbPlayerIsValid(player_)) {
      SbPlayerDestroy(player_);
      player_ = kSbPlayerInvalid;
    }
  }

  void CreatePlayerAndWaitForInitialized() {
    const std::string path = starboard::PrependContentPath(kFixturePath);
    ASSERT_FALSE(path.empty());
    player_ = SbUrlPlayerCreate(("file://" + path).c_str(), kSbWindowInvalid,
                                &PlayerStatusCallback, &EncryptedMediaCallback,
                                &ErrorCallback, this);
    ASSERT_TRUE(SbPlayerIsValid(player_));
    const StatusEvent event =
        WaitForState(kSbPlayerStateInitialized, kPrepareTimeout);
    ASSERT_TRUE(event.valid) << "The player did not report Initialized.";
  }

  // The item the URL player registered its notification observers for.
  // Called on the test thread, which is the main thread on tvOS.
  AVPlayerItem* GetPlayerItem() {
    SBDApplicationPlayer* application_player =
        [SBDGetApplication().playerManager
            applicationPlayerForStarboardPlayer:player_];
    CALayer* layer = application_player.view.layer;
    if (![layer isKindOfClass:[AVPlayerLayer class]]) {
      return nil;
    }
    return ((AVPlayerLayer*)layer).player.currentItem;
  }

  // Posts |name| for |item| from a background queue and returns once it has
  // been posted, without running the main loop.
  static void PostFromBackgroundQueue(NSNotificationName name,
                                      AVPlayerItem* item) {
    dispatch_semaphore_t posted = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      SB_CHECK(![NSThread isMainThread]);
      [[NSNotificationCenter defaultCenter] postNotificationName:name
                                                          object:item];
      dispatch_semaphore_signal(posted);
    });
    dispatch_semaphore_wait(posted, DISPATCH_TIME_FOREVER);
  }

  // Pumps the main loop until |state| is reported, and returns that report.
  // The returned event is invalid if |state| did not arrive in time.
  StatusEvent WaitForState(SbPlayerState state, int64_t timeout) {
    const int64_t wait_end = starboard::CurrentMonotonicTime() + timeout;
    for (;;) {
      const int64_t remaining = wait_end - starboard::CurrentMonotonicTime();
      if (remaining <= 0) {
        return StatusEvent();
      }
      StatusEvent event;
      starboard::RunTestBlockingAction(
          [&] { event = status_events_.GetTimed(remaining); });
      if (event.valid && event.state == state) {
        return event;
      }
    }
  }

  SbPlayer player_ = kSbPlayerInvalid;

 private:
  static void PlayerStatusCallback(SbPlayer player,
                                   void* context,
                                   SbPlayerState state,
                                   int ticket) {
    StatusEvent event;
    event.valid = true;
    event.state = state;
    event.ticket = ticket;
    event.on_main_thread = [NSThread isMainThread];
    SB_LOG(INFO) << "URL player state " << state << " ticket " << ticket
                 << " on_main_thread " << event.on_main_thread;
    static_cast<SbUrlPlayerItemNotificationTest*>(context)->status_events_.Put(
        event);
  }

  static void EncryptedMediaCallback(SbPlayer player,
                                     void* context,
                                     const char* init_data_type,
                                     const unsigned char* init_data,
                                     unsigned int init_data_length) {}

  static void ErrorCallback(SbPlayer player,
                            void* context,
                            SbPlayerError error,
                            const char* message) {
    SB_LOG(INFO) << "URL player error " << error << ": " << message;
  }

  starboard::Queue<StatusEvent> status_events_;
};

TEST_F(SbUrlPlayerItemNotificationTest,
       PlaybackStalledFromBackgroundIsReportedOnMainThread) {
  ASSERT_NO_FATAL_FAILURE(CreatePlayerAndWaitForInitialized());
  AVPlayerItem* item = GetPlayerItem();
  ASSERT_TRUE(item != nil);

  PostFromBackgroundQueue(AVPlayerItemPlaybackStalledNotification, item);

  const StatusEvent event =
      WaitForState(kSbPlayerStatePrerolling, kStateTimeout);
  ASSERT_TRUE(event.valid) << "The stall was not reported as Prerolling.";
  EXPECT_EQ(event.ticket, SB_PLAYER_INITIAL_TICKET);
  EXPECT_TRUE(event.on_main_thread)
      << "Prerolling for a stall was reported off the main thread.";
}

TEST_F(SbUrlPlayerItemNotificationTest,
       DidPlayToEndFromBackgroundIsReportedOnMainThread) {
  ASSERT_NO_FATAL_FAILURE(CreatePlayerAndWaitForInitialized());
  AVPlayerItem* item = GetPlayerItem();
  ASSERT_TRUE(item != nil);

  PostFromBackgroundQueue(AVPlayerItemDidPlayToEndTimeNotification, item);

  const StatusEvent event =
      WaitForState(kSbPlayerStateEndOfStream, kStateTimeout);
  ASSERT_TRUE(event.valid) << "The end of the item was not reported.";
  EXPECT_EQ(event.ticket, SB_PLAYER_INITIAL_TICKET);
  EXPECT_TRUE(event.on_main_thread)
      << "EndOfStream was reported off the main thread.";
}

}  // namespace
}  // namespace nplb

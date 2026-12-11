// Copyright 2017 The Cobalt Authors. All Rights Reserved.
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

#import "starboard/tvos/shared/media/application_player.h"

#import <MediaPlayer/MediaPlayer.h>
#include <pthread.h>
#include <time.h>

#include <algorithm>
#include <limits>

// [ABHIJEET][SEEK] investigation helpers.
#define ABH_US() (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000)
#define ABH_THR()                                                        \
  " mono_us=" << ABH_US() << " main=" << (NSThread.isMainThread ? 1 : 0) \
              << " tid=" << pthread_mach_thread_np(pthread_self())
#define ABH_CT(p) \
  (NSThread.isMainThread ? -1.0 : CMTimeGetSeconds((p).currentTime))

#include "starboard/common/log.h"
#include "starboard/common/time.h"  // [ABHIJEET] PROBE (include check)

// [ABHIJEET] PROBE: probes are enabled per run with SIMCTL_CHILD_ABH_PROBE,
// a comma separated list of: tb, obs, obsreads, main.
static bool AbhProbeEnabled(const char* name) {  // [ABHIJEET] PROBE
  const char* v = getenv("ABH_PROBE");
  return v && strstr(v, name);
}
#include "starboard/media.h"
#import "starboard/tvos/shared/defines.h"
#import "starboard/tvos/shared/media/application_drm_system.h"
#import "starboard/tvos/shared/media/player_manager.h"
#import "starboard/tvos/shared/starboard_application.h"

#ifdef COBALT_INTERNAL_BUILD
#include "cobalt/internal/third_party/platform_drm/platform_drm_common.h"
#else
namespace starboard {
constexpr char kPlatformDrmInitDataType[] = "";
}  // namespace starboard
#endif  // COBALT_INTERNAL_BUILD

/**
 *  @brief The context used to track the player item through KVO.
 */
static const NSString* kPlayerItemStatusContext = @"kPlayerItemStatusContext";

/**
 *  @brief The context used to track the player status through KVO.
 */
static const NSString* kPlayerStatusContext = @"kPlayerStatusContext";

/**
 *  @brief The context used to track the player rate through KVO.
 */
static const NSString* kPlayerRateContext = @"kPlayerRateContext";

/**
 *  @brief The context used to track the HDCP status through KVO.
 */
static const NSString*
    kPlayerOutputObscuredDueToInsufficientExternalProtectionContext =
        @"kPlayerOutputObscuredDueToInsufficientExternalProtectionContext";

/**
 *  @brief The key for a AVURLAsset tracks property.
 */
static NSString* const kTracksKey = @"tracks";

/**
 *  @brief The interval at which we update QoE stats from the player item's
 *      access log.
 */
static NSTimeInterval kAccessLogTimerInterval = 1;

/**
 *  @brief A @c UIView used to display an @c AVPlayer.
 *      See
 * https://developer.apple.com/documentation/avfoundation/avplayerlayer?language=objc
 */
@interface SBDPlayerView : UIView
@property(readonly) AVPlayerLayer* playerLayer;
@property AVPlayer* player;
@end

@implementation SBDPlayerView

+ (Class)layerClass {
  return [AVPlayerLayer class];
}

- (AVPlayerLayer*)playerLayer {
  return (AVPlayerLayer*)self.layer;
}

- (AVPlayer*)player {
  return self.playerLayer.player;
}

- (void)setPlayer:(AVPlayer*)player {
  self.playerLayer.player = player;
}

@end

@implementation SBDApplicationPlayer {
  /**
   *  @brief The @c AVPlayer which is responsible for controlling video
   *      playback.
   */
  AVPlayer* _player;

  /**
   *  @brief The view that will display the @c _player.
   */
  SBDPlayerView* _playerView;

  /**
   *  @brief The current state of the player.
   */
  SbPlayerState _playerState;

  /**
   *  @brief Specifies whether player callbacks should be invoked.
   */
  bool _callbacksEnabled;

  /**
   *  @brief If an error has occurred since the last player state change.
   */
  bool _errorOccurred;

  /**
   *  @brief Specifies whether playback should be paused.
   */
  bool _playerShouldPause;

  /**
   *  @brief The URL of the video asset that should be played.
   */
  NSURL* _url;

  /**
   *  @brief Context to be passed when invoking player callbacks.
   */
  void* _playerContext;

  /**
   *  @brief Callback that should be invoked on player status changes.
   */
  SbPlayerStatusFunc _playerStatusFunc;

  /**
   *  @brief Callback that should be invoked when the player encounters
   *      encrypted media.
   */
  SbPlayerEncryptedMediaInitDataEncounteredCB _encryptedMediaFunc;

  /**
   *  @brief Callback that should be invoked when an error occurs.
   */
  SbPlayerErrorFunc _playerErrorFunc;

  /**
   *  @brief Serial number to help associate callback invocations with
   *      operations on the player.
   */
  int _ticket;

  /**
   *  @brief The @c AVContentKeySession used to be notified when encrypted
   *      media is encountered.
   */
  AVContentKeySession* _keySession;

  /**
   *  @brief A list of @c AVContentKeyRequest instances awaiting a DRM system
   *      to be set on the player.
   */
  NSMutableArray<AVContentKeyRequest*>* _pendingKeyRequests;

  /**
   *  @brief The DRM system that is responsible for authorizing protected
   *      content.
   */
  SBDApplicationDrmSystem* _drmSystem;

  /**
   *  @brief The index of the last-processed event in the source's network
   *      access log.
   */
  NSUInteger _currentAccessLogIndex;

  /**
   *  @brief The number of dropped frames last recorded from the event at
   *      @c _currentAccessLogIndex.
   */
  NSUInteger _lastDroppedFrames;

  /**
   *  @brief The duration in seconds last recorded from the event at
   *      @c _currentAccessLogIndex.
   */
  NSUInteger _lastDurationWatched;

  /**
   *  @brief The timer that when fired updates QoE data from the player item's
   *      access log.
   */
  NSTimer* _accessLogTimer;

  /**
   *  @brief Indicates that the player has been stopped by Starboard. Stop must
   *      be called prior to deallocation.
   */
  BOOL _destroyCalled;

  /**
   *  @brief Indicates that @c kSbPlayerStateInitialized has been reported.
   *      Only accessed on the main thread.
   */
  BOOL _initializedReported;

  /**
   *  @brief Indicates that the output doesn't have hdcp protection.
   */
  bool _insufficientExternalProtection;

  /**
   *  @brief The target of the last seek, in microseconds. Reported as the
   *      current media time while @c _seekPending. Protected by
   *      @synchronized(self).
   */
  NSInteger _seekTime;

  /**
   *  @brief The ticket of the last seek. Protected by @synchronized(self).
   */
  int _seekTicket;

  /**
   *  @brief Indicates that the last seek has not completed yet. Protected by
   *      @synchronized(self).
   */
  bool _seekPending;

  // [ABHIJEET] PROBE: log-only periodic observer and main-thread read timer.
  id _abhObsToken;
  dispatch_queue_t _abhObsQueue;
  dispatch_source_t _abhMainTimer;
  // [ABHIJEET] PROBE (verify): background poller of currentTime / timebase.
  dispatch_source_t _abhPollTimer;
}

@synthesize totalDroppedFrames = _totalDroppedFrames;
@synthesize totalFrames = _totalFrames;
@synthesize frameWidth = _frameWidth;
@synthesize frameHeight = _frameHeight;

- (instancetype)initWithUrl:(NSURL*)url
              playerContext:(void*)playerContext
           playerStatusFunc:(SbPlayerStatusFunc)statusFunc
     encryptedMediaCallback:
         (SbPlayerEncryptedMediaInitDataEncounteredCB)encryptedMediaCallback
            playerErrorFunc:(SbPlayerErrorFunc)errorFunc {
  if (self) {
    _url = url;
    _playerContext = playerContext;
    _playerStatusFunc = statusFunc;
    _encryptedMediaFunc = encryptedMediaCallback;
    _playerErrorFunc = errorFunc;
    _ticket = SB_PLAYER_INITIAL_TICKET;
    _callbacksEnabled = true;
    _errorOccurred = false;
    _playerShouldPause = false;
    _insufficientExternalProtection = false;

    CGRect frame = [UIScreen mainScreen].bounds;
    _playerView = [[SBDPlayerView alloc] initWithFrame:frame];

    _pendingKeyRequests = [NSMutableArray array];

#if TARGET_OS_EMBEDDED
    _keySession = [AVContentKeySession
        contentKeySessionWithKeySystem:AVContentKeySystemFairPlayStreaming];
    [_keySession setDelegate:self
                       queue:dispatch_queue_create("keySessionQueue", NULL)];
#endif  // TARGET_OS_EMBEDDED

    [self loadAsset];

    [[NSNotificationCenter defaultCenter]
        addObserver:self
           selector:@selector(applicationWillResignActive)
               name:UIApplicationWillResignActiveNotification
             object:nil];
    [[NSNotificationCenter defaultCenter]
        addObserver:self
           selector:@selector(applicationDidBecomeActive)
               name:UIApplicationDidBecomeActiveNotification
             object:nil];

    // It's possible for the application to become paused just before we've
    // registered for the notifications, so check the current application state
    // too.
    if (UIApplication.sharedApplication.applicationState !=
        UIApplicationStateActive) {
      _playerShouldPause = true;
    }
  }
  return self;
}

- (void)dealloc {
  SB_DCHECK(_destroyCalled) << "Player was not shutdown prior to deallocation!";
  [[NSNotificationCenter defaultCenter]
      removeObserver:self
                name:UIApplicationWillResignActiveNotification
              object:nil];
  [[NSNotificationCenter defaultCenter]
      removeObserver:self
                name:UIApplicationDidBecomeActiveNotification
              object:nil];
}

- (void)applicationWillResignActive {
  dispatch_async(dispatch_get_main_queue(), ^{
    // It's possible that the player has not been instantiated yet, so set a
    // flag to tell the player to pause as soon as possible.
    self->_playerShouldPause = true;
    // Only pause while presenting to keep things simple.
    if (self->_playerState == kSbPlayerStatePresenting) {
      [self->_player pause];
    }
  });
}

- (void)applicationDidBecomeActive {
  _playerShouldPause = false;
}

- (UIView*)view {
  return _playerView;
}

- (void)loadAsset {
  AVURLAsset* URLAsset = [[AVURLAsset alloc] initWithURL:_url options:nil];
  [_keySession addContentKeyRecipient:URLAsset];
  [URLAsset
      loadValuesAsynchronouslyForKeys:@[ kTracksKey ]
                    completionHandler:^{
                      NSError* error;
                      AVKeyValueStatus status =
                          [URLAsset statusOfValueForKey:kTracksKey
                                                  error:&error];
                      dispatch_async(dispatch_get_main_queue(), ^{
                        if (self->_destroyCalled) {
                          return;
                        }
                        if (status == AVKeyValueStatusLoaded) {
                          [self assetTracksLoadedForAsset:URLAsset];
                          return;
                        }
                        SB_LOG(ERROR)
                            << "[UrlPlayer] Failed to load the asset tracks: "
                            <<
                            [NSString stringWithFormat:@"%@", error].UTF8String;
                        [self
                            updatePlayerError:
                                (SbPlayerError)kSbUrlPlayerErrorSrcNotSupported
                                      message:@"AV key value is not loaded."];
                      });
                    }];
}

- (void)assetTracksLoadedForAsset:(AVURLAsset*)URLAsset {
  if (_destroyCalled) {
    return;
  }
  AVPlayerItem* playerItem = [AVPlayerItem playerItemWithAsset:URLAsset];
  [playerItem addObserver:self
               forKeyPath:@"status"
                  options:0
                  context:&kPlayerItemStatusContext];

  [[NSNotificationCenter defaultCenter]
      addObserver:self
         selector:@selector(playerItemDidReachEnd:)
             name:AVPlayerItemDidPlayToEndTimeNotification
           object:playerItem];

  [[NSNotificationCenter defaultCenter]
      addObserver:self
         selector:@selector(playbackStalled:)
             name:AVPlayerItemPlaybackStalledNotification
           object:playerItem];

  _player = [AVPlayer playerWithPlayerItem:playerItem];

  [_player addObserver:self
            forKeyPath:@"status"
               options:0
               context:&kPlayerStatusContext];
  [_player addObserver:self
            forKeyPath:@"rate"
               options:0
               context:&kPlayerRateContext];
  [_player
      addObserver:self
       forKeyPath:@"outputObscuredDueToInsufficientExternalProtection"
          options:0
          context:
              &kPlayerOutputObscuredDueToInsufficientExternalProtectionContext];

  _playerView.player = _player;

  // [ABHIJEET] PROBE: default actionAtItemEnd and enabled probes.
  SB_LOG(INFO) << "[ABHIJEET][SEEK] PROBE actionAtItemEnd="
               << (int)_player.actionAtItemEnd << " probes="
               << (getenv("ABH_PROBE") ? getenv("ABH_PROBE") : "none")
               << ABH_THR();
  // [ABHIJEET] PROBE: log-only periodic time observer on a private queue.
  if (AbhProbeEnabled("obs")) {
    _abhObsQueue =
        dispatch_queue_create("abhProbeObserverQueue", DISPATCH_QUEUE_SERIAL);
    __weak AVPlayer* abhWeakPlayer = _player;
    __weak SBDApplicationPlayer* abhWeakSelf = self;
    const bool abhReads = AbhProbeEnabled("obsreads");
    const bool abhDateFirst = AbhProbeEnabled("datefirst");
    __block uint64_t abhLast = 0;
    _abhObsToken = [_player
        addPeriodicTimeObserverForInterval:CMTimeMake(200000, 1000000)
                                     queue:_abhObsQueue
                                usingBlock:^(CMTime time) {
                                  const uint64_t abhNow = ABH_US();
                                  AVPlayer* p = abhWeakPlayer;
                                  SBDApplicationPlayer* me = abhWeakSelf;
                                  const int tcs =
                                      p ? (int)p.timeControlStatus : -1;
                                  const float rate = p ? p.rate : -1;
                                  const uint64_t r0 = ABH_US();
                                  double ct = -2, cd = -2;
                                  uint64_t r1 = r0, r2 = r0;
                                  if (abhReads && p && abhDateFirst) {
                                    // [ABHIJEET] PROBE: date read first; ct_us
                                    // is then the date read.
                                    NSDate* d = p.currentItem.currentDate;
                                    cd = d ? d.timeIntervalSince1970 : 0;
                                    r1 = ABH_US();
                                    ct = CMTimeGetSeconds(p.currentTime);
                                    r2 = ABH_US();
                                  } else if (abhReads && p) {
                                    ct = CMTimeGetSeconds(p.currentTime);
                                    r1 = ABH_US();
                                    NSDate* d = p.currentItem.currentDate;
                                    cd = d ? d.timeIntervalSince1970 : 0;
                                    r2 = ABH_US();
                                  }
                                  SB_LOG(INFO)
                                      << "[ABHIJEET][SEEK] PROBE observer t="
                                      << CMTimeGetSeconds(time)
                                      << " tcs=" << tcs << " rate=" << rate
                                      << " ticket=" << (me ? me->_ticket : -1)
                                      << " since_prev_us="
                                      << (abhLast ? abhNow - abhLast : 0)
                                      << " status_rate_us=" << (r0 - abhNow)
                                      << " ct=" << ct << " ct_us=" << (r1 - r0)
                                      << " date=" << std::fixed << cd
                                      << std::defaultfloat
                                      << " date_first=" << (int)abhDateFirst
                                      << " date_us=" << (r2 - r1)
                                      << " sb_mono_us="
                                      << starboard::CurrentMonotonicTime()
                                      << ABH_THR();
                                  abhLast = abhNow;
                                }];
  }
  // [ABHIJEET] PROBE: main-thread currentTime/currentDate reads every 100 ms.
  if (AbhProbeEnabled("main")) {
    __weak SBDApplicationPlayer* abhWeakSelf2 = self;
    __block int abhN = 0;
    _abhMainTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                           dispatch_get_main_queue());
    dispatch_source_set_timer(_abhMainTimer, DISPATCH_TIME_NOW,
                              100 * NSEC_PER_MSEC, 5 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(_abhMainTimer, ^{
      SBDApplicationPlayer* me = abhWeakSelf2;
      if (!me || !me->_player) {
        return;
      }
      [me abhProbeMainRead:"timer" force:(++abhN % 20) == 0];
    });
    dispatch_resume(_abhMainTimer);
  }

  // [ABHIJEET] PROBE (verify): "ctpoll" reads currentTime and the timebase
  // every 10 ms on a private queue; "tbpoll" reads only the timebase every
  // 5 ms. Logs blocks over 2 ms and every timebase rate change.
  if (AbhProbeEnabled("ctpoll") || AbhProbeEnabled("tbpoll")) {
    const bool abhReadCt = AbhProbeEnabled("ctpoll");
    __weak AVPlayer* abhPollPlayer = _player;
    __block double abhLastRate = -2;
    __block uint64_t abhLastLog = 0;
    _abhPollTimer = dispatch_source_create(
        DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
        dispatch_queue_create("abhProbePollQueue", DISPATCH_QUEUE_SERIAL));
    const uint64_t abhPeriod = (abhReadCt ? 10 : 5) * NSEC_PER_MSEC;
    dispatch_source_set_timer(_abhPollTimer, DISPATCH_TIME_NOW, abhPeriod,
                              NSEC_PER_MSEC);
    dispatch_source_set_event_handler(_abhPollTimer, ^{
      AVPlayer* pp = abhPollPlayer;
      if (!pp) {
        return;
      }
      const uint64_t q0 = ABH_US();
      CMTimebaseRef tb = pp.currentItem.timebase;
      CMTime tbt = kCMTimeInvalid;
      Float64 tbr = -1;
      if (tb) {
        CMTimebaseGetTimeAndRate(tb, &tbt, &tbr);
      }
      const uint64_t q1 = ABH_US();
      double ct = -2;
      if (abhReadCt) {
        ct = CMTimeGetSeconds(pp.currentTime);
      }
      const uint64_t q2 = ABH_US();
      const bool rateChanged = tbr != abhLastRate;
      if (rateChanged || q2 - q1 > 2000 || q0 - abhLastLog > 1000000) {
        SB_LOG(INFO) << "[ABHIJEET][SEEK] PROBE poll tb_t="
                     << (CMTIME_IS_NUMERIC(tbt) ? CMTimeGetSeconds(tbt) : -1.0)
                     << " tb_rate=" << tbr << " prev_tb_rate=" << abhLastRate
                     << " tb_us=" << (q1 - q0) << " ct=" << ct
                     << " ct_us=" << (q2 - q1) << " start_us=" << q1
                     << ABH_THR();
        abhLastLog = q0;
      }
      abhLastRate = tbr;
    });
    dispatch_resume(_abhPollTimer);
  }

  // The player may have become ready before its observer was added.
  [self reportInitializedIfPrepared];
}

- (void)playbackStalled:(NSNotification*)notification {
  SB_LOG(INFO) << "[ABHIJEET][SEEK] playbackStalled -> Prerolling ticket="
               << _ticket << ABH_THR();
  [self updatePlayerStateOnMainThread:kSbPlayerStatePrerolling];
}

- (void)playerItemDidReachEnd:(NSNotification*)notification {
  SB_LOG(INFO) << "[ABHIJEET][SEEK] playerItemDidReachEnd ticket=" << _ticket
               << ABH_THR();
  [self updatePlayerStateOnMainThread:kSbPlayerStateEndOfStream];
}

// AVPlayerItem notifications may be posted on a thread other than the one the
// observer registered on (AVPlayerItem.h), while the player state, and the
// ticket it is reported with, are written on the main thread. A notification
// that already arrives on the main thread is handled in place, so it keeps its
// order relative to seeks queued on the main queue.
- (void)updatePlayerStateOnMainThread:(SbPlayerState)state {
  if ([NSThread isMainThread]) {
    [self updatePlayerState:state];
    return;
  }
  __weak SBDApplicationPlayer* weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    [weakSelf updatePlayerState:state];
  });
}

- (void)playerStatusDidChange:(AVPlayer*)player {
  switch (player.status) {
    case AVPlayerStatusReadyToPlay: {
      dispatch_async(dispatch_get_main_queue(), ^{
        [self reportInitializedIfPrepared];
      });
      return;
    }
    case AVPlayerStatusUnknown:
      return;
    case AVPlayerStatusFailed: {
      NSString* errorMessage = [NSString stringWithFormat:@"%@", player.error];
      dispatch_async(dispatch_get_main_queue(), ^{
        [self updatePlayerError:kSbPlayerErrorDecode message:errorMessage];
      });
      return;
    }
  }
}

- (void)playerItemStatusDidChange:(AVPlayerItem*)playerItem {
  switch (playerItem.status) {
    case AVPlayerItemStatusReadyToPlay: {
      dispatch_async(dispatch_get_main_queue(), ^{
        [self reportInitializedIfPrepared];
      });
      return;
    }
    case AVPlayerItemStatusUnknown: {
      dispatch_async(dispatch_get_main_queue(), ^{
        [self updatePlayerError:kSbPlayerErrorDecode
                        message:@"AV key item status unknown."];
      });
      return;
    }
    case AVPlayerItemStatusFailed: {
      NSError* error = playerItem.error;
      NSString* errorMessage = [NSString stringWithFormat:@"%@", error];
      dispatch_async(dispatch_get_main_queue(), ^{
        [self updatePlayerError:kSbPlayerErrorDecode message:errorMessage];
      });
      return;
    }
  }
}

- (void)reportInitializedIfPrepared {
  if (_initializedReported || _errorOccurred ||
      _player.status != AVPlayerStatusReadyToPlay ||
      _player.currentItem.status != AVPlayerItemStatusReadyToPlay) {
    return;
  }
  _initializedReported = YES;
  SB_LOG(INFO) << "[UrlPlayer] AVPlayer and its item are ready to play.";
  [self updatePlayerState:kSbPlayerStateInitialized];
}

- (void)startAccessLogTimer {
  if (!_accessLogTimer) {
    _accessLogTimer =
        [NSTimer scheduledTimerWithTimeInterval:kAccessLogTimerInterval
                                         target:self
                                       selector:@selector(updatePlayerInfo)
                                       userInfo:nil
                                        repeats:YES];
    [_accessLogTimer fire];
  }
}

- (void)stopAccessLogTimer {
  [_accessLogTimer invalidate];
  _accessLogTimer = nil;
}

- (void)observeValueForKeyPath:(NSString*)keyPath
                      ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey, id>*)change
                       context:(void*)context {
  if (context == &kPlayerItemStatusContext) {
    [self playerItemStatusDidChange:object];
    return;
  } else if (context == &kPlayerStatusContext) {
    [self playerStatusDidChange:object];
    return;
  } else if (context == &kPlayerRateContext) {
    __weak AVPlayer* player = _player;
    dispatch_async(dispatch_get_main_queue(), ^{
      if (!player) {
        return;
      }
      if (player.rate <= 0) {
        [self stopAccessLogTimer];
      } else {
        [self startAccessLogTimer];
      }
    });
    return;
  } else if (context ==
             &kPlayerOutputObscuredDueToInsufficientExternalProtectionContext) {
    _insufficientExternalProtection =
        _player.outputObscuredDueToInsufficientExternalProtection;
    if (_insufficientExternalProtection) {
      // Wait for 5s and check the hdcp status again. Apple TV may report
      // insufficient external protection right after wakes up the device and
      // recover in 1-2 seconds. Also, when Apple TV loses the connection to TV,
      // it will report insufficient external protection immediately, but the
      // app will enter inactive state in 1-2 seconds, it's not necessary to
      // report an error, as AVPlayer can recover itself after the connection is
      // resumed.
      const int64_t kInsufficientExternalProtectionTimeout = 5.0 * NSEC_PER_SEC;
      __weak SBDApplicationPlayer* application_player = self;
      __weak AVPlayer* player = _player;
      dispatch_after(
          dispatch_time(DISPATCH_TIME_NOW,
                        kInsufficientExternalProtectionTimeout),
          dispatch_get_main_queue(), ^{
            if (!application_player || !player ||
                UIApplication.sharedApplication.applicationState !=
                    UIApplicationStateActive) {
              return;
            }
            if (player.outputObscuredDueToInsufficientExternalProtection) {
              [application_player
                  updatePlayerError:kSbPlayerErrorDecode
                            message:@"Output obscured due to HDCP"];
            }
          });
    }
    return;
  }

  [super observeValueForKeyPath:keyPath
                       ofObject:object
                         change:change
                        context:context];
}

- (void)setBoundsX:(NSInteger)x
                 y:(NSInteger)y
             width:(NSInteger)width
            height:(NSInteger)height {
  dispatch_async(dispatch_get_main_queue(), ^{
    CGFloat scale = [UIScreen mainScreen].scale;
    CGRect frame =
        CGRectMake(x / scale, y / scale, width / scale, height / scale);
    [self->_playerView setFrame:frame];
  });
}

- (void)setZIndex:(NSInteger)zIndex {
  // NOOP
}

- (BOOL)paused {
  return _player.timeControlStatus == AVPlayerTimeControlStatusPaused;
}

- (void)setPaused:(BOOL)paused {
  SB_LOG(INFO) << "[ABHIJEET][SEEK] setPaused " << (int)paused << ABH_THR();
  if (paused) {
    [_player pause];
    return;
  }
  [_player play];
}

- (double)playbackRate {
  return _player.rate;
}

- (void)setPlaybackRate:(double)playbackRate {
  SB_LOG(INFO) << "[ABHIJEET][SEEK] setPlaybackRate " << playbackRate
               << " avplayer_rate=" << _player.rate
               << " avplayer_t=" << ABH_CT(_player) << ABH_THR();
  if (_player.rate == playbackRate) {
    return;
  }
  _player.rate = playbackRate;
  // [ABHIJEET] PROBE (verify): timebase right after the rate setter returns,
  // on the same thread, before anything else can block.
  if (AbhProbeEnabled("ratelag")) {
    const uint64_t r0 = ABH_US();
    CMTimebaseRef tb = _player.currentItem.timebase;
    CMTime tbt = kCMTimeInvalid;
    Float64 tbr = -1;
    if (tb) {
      CMTimebaseGetTimeAndRate(tb, &tbt, &tbr);
    }
    const uint64_t r1 = ABH_US();
    SB_LOG(INFO) << "[ABHIJEET][SEEK] PROBE ratelag after_set rate="
                 << playbackRate << " tb_t="
                 << (CMTIME_IS_NUMERIC(tbt) ? CMTimeGetSeconds(tbt) : -1.0)
                 << " tb_rate=" << tbr << " read_us=" << (r1 - r0) << ABH_THR();
  }
}

- (NSInteger)totalDroppedFrames {
  return _totalDroppedFrames;
}

- (double)volume {
  return _player.volume;
}

- (void)setVolume:(double)volume {
  SB_LOG(INFO) << "[ABHIJEET][SEEK] setVolume " << volume << ABH_THR();
  _player.volume = volume;
}

- (NSInteger)currentMediaTime {
  // Called from SbPlayerGetInfo(), which must not block. AVPlayer.currentTime
  // can block for tens of ms after a seek or a rate change, but the item's
  // timebase does not. The timebase keeps the old time until the seek
  // completes, so the seek target is reported until then.
  @synchronized(self) {
    if (_seekPending) {
      return _seekTime;
    }
  }
  // The item owns the timebase, so hold the item while the timebase is read.
  AVPlayerItem* item = _player.currentItem;
  CMTimebaseRef timebase = item.timebase;
  if (!timebase) {
    return 0;
  }
  int64_t mediaTime = CMTimeConvertScale(CMTimebaseGetTime(timebase), 1000000,
                                         kCMTimeRoundingMethod_QuickTime)
                          .value;
  return std::max(mediaTime, 0ll);
}

- (NSRange)bufferRange {
  if (!_player) {
    return NSMakeRange(0, 0);
  }

  NSValue* loadedTimeRangeValue =
      _player.currentItem.loadedTimeRanges.lastObject;
  CMTimeRange loadedTimeRange = loadedTimeRangeValue.CMTimeRangeValue;

  CMTime bufferStart = loadedTimeRange.start;
  if (bufferStart.timescale == 0) {
    return NSMakeRange(0, 0);
  }
  float startSeconds = (float)bufferStart.value / bufferStart.timescale;
  float startTimestamp = startSeconds * 1000000;

  CMTime bufferDuration = loadedTimeRange.duration;
  if (bufferDuration.timescale == 0) {
    return NSMakeRange(0, 0);
  }
  float durationSeconds =
      (float)bufferDuration.value / bufferDuration.timescale;
  float durationTimestamp = durationSeconds * 1000000;

  return NSMakeRange(startTimestamp, durationTimestamp);
}

- (void)setCurrentMediaTime:(NSInteger)currentMediaTime {
  if (_player.status != AVPlayerStatusReadyToPlay ||
      _player.currentItem.status != AVPlayerItemStatusReadyToPlay) {
    SB_LOG(ERROR) << "[UrlPlayer] Seek to " << currentMediaTime
                  << " ignored: the player is not ready to play.";
    @synchronized(self) {
      // Left set if a later seek is pending.
      if (_seekTicket == _ticket) {
        _seekPending = false;
      }
    }
    return;
  }
  SB_LOG(INFO) << "[ABHIJEET][SEEK] setCurrentMediaTime target_us="
               << currentMediaTime << " ticket=" << _ticket

               << " avplayer_t=" << ABH_CT(_player) << ABH_THR();
  [self updatePlayerState:kSbPlayerStatePrerolling];
  const int seekTicket = _ticket;
  __weak SBDApplicationPlayer* weakSelf = self;
  const int abhStartTicket = _ticket;
  const NSInteger abhTarget = currentMediaTime;
  const uint64_t abhT0 = ABH_US();
  [_player seekToTime:CMTimeMake(currentMediaTime, 1000000)
        toleranceBefore:kCMTimeZero
         toleranceAfter:kCMTimeZero
      completionHandler:^(BOOL finished) {
        // AVPlayer does not document this handler's queue; |_ticket| is
        // written on main.
        dispatch_async(dispatch_get_main_queue(), ^{
          SBDApplicationPlayer* strongSelf = weakSelf;
          SB_LOG(INFO) << "[ABHIJEET][SEEK] seekToTime completion finished="
                       << (int)finished << " target_us=" << abhTarget
                       << " start_ticket=" << abhStartTicket << " cur_ticket="
                       << (strongSelf ? strongSelf->_ticket : -999)
                       << " avplayer_t="
                       << (strongSelf ? ABH_CT(strongSelf->_player) : -1.0)
                       << " since_issue_us=" << (ABH_US() - abhT0) << ABH_THR();
          if (!strongSelf) {
            return;
          }
          // [ABHIJEET] PROBE: main-thread read in the seek completion.
          if (AbhProbeEnabled("main")) {
            [strongSelf abhProbeMainRead:"completion" force:true];
          }
          // A newer seek has replaced this one and reports its own completion.
          if (seekTicket != strongSelf->_ticket) {
            return;
          }
          @synchronized(strongSelf) {
            // Left set if a later seek is pending.
            if (strongSelf->_seekTicket == seekTicket) {
              strongSelf->_seekPending = false;
            }
          }
          [strongSelf updatePlayerState:kSbPlayerStatePresenting];
        });
      }];
  SB_LOG(INFO) << "[ABHIJEET][SEEK] seekToTime returned target_us="
               << currentMediaTime << " took_us=" << (ABH_US() - abhT0)
               << ABH_THR();
  // [ABHIJEET] PROBE: main-thread read right after the seek is issued.
  if (AbhProbeEnabled("main")) {
    [self abhProbeMainRead:"after_seek_issue" force:true];
  }
}

// [ABHIJEET] PROBE: timed currentTime/currentDate reads on main.
- (void)abhProbeMainRead:(const char*)where force:(bool)force {
  AVPlayer* p = _player;
  // [ABHIJEET] PROBE: with "maindatefirst", currentDate is read before
  // currentTime, so its own cost is not hidden by a prior currentTime block.
  static const bool dateFirst = AbhProbeEnabled("maindatefirst");
  double ct = 0;
  NSDate* d = nil;
  uint64_t ct_us = 0, date_us = 0;
  const uint64_t t0 = ABH_US();
  if (dateFirst) {
    d = p.currentItem.currentDate;
    const uint64_t t1 = ABH_US();
    ct = CMTimeGetSeconds(p.currentTime);
    const uint64_t t2 = ABH_US();
    date_us = t1 - t0;
    ct_us = t2 - t1;
  } else {
    ct = CMTimeGetSeconds(p.currentTime);
    const uint64_t t1 = ABH_US();
    d = p.currentItem.currentDate;
    const uint64_t t2 = ABH_US();
    ct_us = t1 - t0;
    date_us = t2 - t1;
  }
  if (force || ct_us + date_us > 1000) {
    SB_LOG(INFO) << "[ABHIJEET][SEEK] PROBE main read where=" << where
                 << " date_first=" << (int)dateFirst << " ct=" << ct
                 << " ct_us=" << ct_us << " date=" << std::fixed
                 << (d ? d.timeIntervalSince1970 : 0) << std::defaultfloat
                 << " date_us=" << date_us << " ticket=" << _ticket
                 << ABH_THR();
  }
}

// [ABHIJEET] PROBE: timebase vs currentTime, called from SbPlayerGetInfo().
- (void)abhProbeGetInfo {
  AVPlayer* p = _player;
  if (!p) {
    return;
  }
  // [ABHIJEET] PROBE (verify): the getters GetInfo keeps after the fix, timed
  // as the first AVFoundation reads of the call, then currentTime.
  static const bool first0 = AbhProbeEnabled("first0");
  if (first0) {
    const uint64_t g0 = ABH_US();
    const AVPlayerStatus ps = p.status;
    const uint64_t g1 = ABH_US();
    AVPlayerItem* gi = p.currentItem;
    const AVPlayerItemStatus is = gi.status;
    const uint64_t g2 = ABH_US();
    const CMTime gd = gi.duration;
    const uint64_t g3 = ABH_US();
    const AVPlayerTimeControlStatus gtcs = p.timeControlStatus;
    const uint64_t g4 = ABH_US();
    const float gr = p.rate;
    const uint64_t g5 = ABH_US();
    const float gv = p.volume;
    const uint64_t g6 = ABH_US();
    const CMTime gct = p.currentTime;
    const uint64_t g7 = ABH_US();
    SB_LOG(INFO) << "[ABHIJEET][SEEK] PROBE first0 status_us=" << (g1 - g0)
                 << " item_status_us=" << (g2 - g1)
                 << " duration_us=" << (g3 - g2) << " tcs_us=" << (g4 - g3)
                 << " rate_us=" << (g5 - g4) << " volume_us=" << (g6 - g5)
                 << " then_ct_us=" << (g7 - g6) << " status=" << (int)ps
                 << " item_status=" << (int)is << " dur="
                 << (CMTIME_IS_NUMERIC(gd) ? CMTimeGetSeconds(gd) : -1.0)
                 << " tcs=" << (int)gtcs << " rate=" << gr << " vol=" << gv
                 << " ct="
                 << (CMTIME_IS_NUMERIC(gct) ? CMTimeGetSeconds(gct) : -1.0)
                 << " ticket=" << _ticket << ABH_THR();
  }
  // [ABHIJEET] PROBE: time one getter first in the GetInfo call, before any
  // other AVPlayer read can absorb the block.
  static const bool xrFirst = AbhProbeEnabled("xrfirst");
  static const bool dateFirst = AbhProbeEnabled("gidatefirst");
  if (xrFirst || dateFirst) {
    const uint64_t f0 = ABH_US();
    double v = 0;
    if (xrFirst) {
      v = self.bufferRange.length;
    } else {
      NSDate* d = p.currentItem.currentDate;
      v = d ? d.timeIntervalSince1970 : 0;
    }
    const uint64_t f1 = ABH_US();
    const CMTime ct = p.currentTime;
    const uint64_t f2 = ABH_US();
    SB_LOG(INFO) << "[ABHIJEET][SEEK] PROBE getinfo-first what="
                 << (xrFirst ? "bufferRange" : "currentDate")
                 << " first_us=" << (f1 - f0) << " value=" << std::fixed << v
                 << std::defaultfloat << " then_ct_us=" << (f2 - f1)
                 << " ct=" << CMTimeGetSeconds(ct) << " ticket=" << _ticket
                 << ABH_THR();
  }
  static const bool enabled = AbhProbeEnabled("tb");
  if (!enabled) {
    return;
  }
  const uint64_t t0 = ABH_US();
  AVPlayerItem* item = p.currentItem;
  const uint64_t t1 = ABH_US();
  CMTimebaseRef tb = item.timebase;
  const uint64_t t2 = ABH_US();
  // [ABHIJEET] PROBE (verify): CMTimebaseGetTime alone, then
  // CMTimebaseGetRate alone, before CMTimebaseGetTimeAndRate.
  CMTime tbOnly = tb ? CMTimebaseGetTime(tb) : kCMTimeInvalid;
  const uint64_t t2a = ABH_US();
  const Float64 tbRateOnly = tb ? CMTimebaseGetRate(tb) : -1;
  const uint64_t t2b = ABH_US();
  CMTime tbTime = kCMTimeInvalid;
  Float64 tbRate = -1;
  if (tb) {
    CMTimebaseGetTimeAndRate(tb, &tbTime, &tbRate);
  }
  const uint64_t t3 = ABH_US();
  SB_LOG(INFO) << "[ABHIJEET][SEEK] PROBE tbonly gettime_us=" << (t2a - t2)
               << " getrate_us=" << (t2b - t2a) << " t="
               << (CMTIME_IS_NUMERIC(tbOnly) ? CMTimeGetSeconds(tbOnly) : -1.0)
               << " rate=" << tbRateOnly << ABH_THR();
  const CMTime ct = p.currentTime;
  const uint64_t t4 = ABH_US();
  SB_LOG(INFO) << "[ABHIJEET][SEEK] PROBE getinfo tb_t="
               << (CMTIME_IS_NUMERIC(tbTime) ? CMTimeGetSeconds(tbTime) : -1.0)
               << " tb_rate=" << tbRate << " ct="
               << (CMTIME_IS_NUMERIC(ct) ? CMTimeGetSeconds(ct) : -1.0)
               << " item_us=" << (t1 - t0) << " timebase_us=" << (t2 - t1)
               << " tbget_us=" << (t3 - t2b) << " ct_us=" << (t4 - t3)
               << " ticket=" << _ticket << ABH_THR();
}

- (void)seekTo:(NSInteger)time ticket:(int)ticket {
  // Set before returning, so that SbPlayerGetInfo() reports the target as soon
  // as SbPlayerSeek() returns.
  @synchronized(self) {
    _seekTime = time;
    _seekTicket = ticket;
    _seekPending = true;
  }
  SB_LOG(INFO) << "[ABHIJEET][SEEK] seekTo (caller) target_us=" << time
               << " ticket=" << ticket << ABH_THR();
  dispatch_async(dispatch_get_main_queue(), ^{
    SB_LOG(INFO) << "[ABHIJEET][SEEK] seekTo (main queue) target_us=" << time
                 << " ticket " << self->_ticket << " -> " << ticket
                 << " initialized=" << (int)self->_initializedReported
                 << ABH_THR();
    // Return before assigning _ticket, so that the Initialized still to come
    // carries SB_PLAYER_INITIAL_TICKET.
    if (!self->_initializedReported) {
      SB_LOG(WARNING) << "[UrlPlayer] Seek to " << time
                      << " ignored: the player is not initialized yet.";
      @synchronized(self) {
        // Left set if a later seek is pending.
        if (self->_seekTicket == ticket) {
          self->_seekPending = false;
        }
      }
      return;
    }
    self->_ticket = ticket;
    self.currentMediaTime = time;
  });
}

- (NSTimeInterval)currentDate {
  // Called from SbPlayerGetInfo(), which must not block, but
  // AVPlayerItem.currentDate blocks like AVPlayer.currentTime. Nothing reads
  // SbPlayerInfo.start_date on tvOS, so no date is reported.
  return 0;
}

- (NSInteger)duration {
  if (_errorOccurred || _player.status != AVPlayerStatusReadyToPlay ||
      _player.currentItem.status != AVPlayerItemStatusReadyToPlay) {
    return SB_PLAYER_NO_DURATION;
  }
  CMTime endTime = _player.currentItem.duration;
  if (CMTIME_IS_INDEFINITE(endTime)) {
    return NSIntegerMax;
  }
  if (!CMTIME_IS_NUMERIC(endTime)) {
    return SB_PLAYER_NO_DURATION;
  }
  return static_cast<NSInteger>(CMTimeGetSeconds(endTime) * 1000000);
}

- (void)disableCallbacks {
  @synchronized(self) {
    _callbacksEnabled = false;
  }
}

- (void)destroy {
  SB_LOG(INFO) << "[ABHIJEET][SEEK] destroy" << ABH_THR();
  _destroyCalled = YES;
  [self stopAccessLogTimer];
  [self removePlayerNotifications];
  [self shutdownPlayer];
}

- (HdcpProtectionState)hdcpState {
  if (_insufficientExternalProtection) {
    return kHdcpProtectionStateUnauthenticated;
  }
  if (_player && _drmSystem && _player.currentItem &&
      _player.currentItem.status == AVPlayerItemStatusReadyToPlay) {
    return kHdcpProtectionStateAuthenticated;
  }
  return kHdcpProtectionStateUnknown;
}

- (void)updatePlayerState:(SbPlayerState)state {
  if (_destroyCalled) {
    return;
  }
  SB_LOG(INFO) << "[ABHIJEET][SEEK] updatePlayerState state=" << state
               << " ticket=" << _ticket << " avplayer_t=" << ABH_CT(_player)
               << ABH_THR();
  _playerState = state;
  _errorOccurred = false;
  if (state == kSbPlayerStateInitialized || state == kSbPlayerStatePresenting) {
    CGSize naturalSize = _player.currentItem.presentationSize;
    _frameWidth = naturalSize.width;
    _frameHeight = naturalSize.height;
  }

  @synchronized(self) {
    if (_callbacksEnabled) {
      SBDPlayerManager* playerManager = SBDGetApplication().playerManager;
      SbPlayer starboardPlayer =
          [playerManager starboardPlayerForApplicationPlayer:self];
      _playerStatusFunc(starboardPlayer, _playerContext, _playerState, _ticket);
    }
  }

  // Only pause while presenting to keep things simple.
  if (_playerShouldPause && state == kSbPlayerStatePresenting) {
    [_player pause];
  }
}

- (void)updatePlayerError:(SbPlayerError)error message:(NSString*)message {
  if (_destroyCalled || _errorOccurred) {
    return;
  }
  _errorOccurred = true;

  @synchronized(self) {
    if (_callbacksEnabled) {
      SBDPlayerManager* playerManager = SBDGetApplication().playerManager;
      SbPlayer starboardPlayer =
          [playerManager starboardPlayerForApplicationPlayer:self];

      NSUInteger stringLength =
          [message lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
      char* str = static_cast<char*>(calloc(stringLength + 1, sizeof(char)));
      [message getCString:str
                maxLength:stringLength + 1
                 encoding:NSUTF8StringEncoding];

      _playerErrorFunc(starboardPlayer, _playerContext, error, str);
      free(str);
    }
  }
}

- (SBDApplicationDrmSystem*)drmSystem {
  return _drmSystem;
}

- (void)processKeyRequest:(AVContentKeyRequest*)keyRequest {
  if ([_drmSystem processKeyRequest:keyRequest]) {
    @synchronized(self) {
      if (_callbacksEnabled) {
        SBDPlayerManager* playerManager = SBDGetApplication().playerManager;
        SbPlayer starboardPlayer =
            [playerManager starboardPlayerForApplicationPlayer:self];
        NSString* urlString = keyRequest.identifier;
        NSData* urlStringData =
            [urlString dataUsingEncoding:NSUTF16LittleEndianStringEncoding];
        uint32_t urlStringDataLength = urlStringData.length;
        NSMutableData* initData =
            [NSMutableData dataWithBytes:&urlStringDataLength
                                  length:sizeof(urlStringDataLength)];
        [initData appendData:urlStringData];
        _encryptedMediaFunc(starboardPlayer, _playerContext,
                            starboard::kPlatformDrmInitDataType,
                            static_cast<const unsigned char*>(initData.bytes),
                            initData.length);
      }
    }
  }
}

- (void)setDrmSystem:(SBDApplicationDrmSystem*)drmSystem {
  _drmSystem = drmSystem;
  _drmSystem.keySession = _keySession;

  // Process any queued key requests.
  @synchronized(_pendingKeyRequests) {
    for (AVContentKeyRequest* keyRequest in _pendingKeyRequests) {
      dispatch_async(_keySession.delegateQueue, ^{
        [self processKeyRequest:keyRequest];
      });
    }
    [_pendingKeyRequests removeAllObjects];
  }
}

- (void)shutdownPlayer {
  _player.rate = 0;
  SB_LOG(INFO) << "[ABHIJEET][SEEK] shutdownPlayer replacing item with nil"
               << ABH_THR();
  [_player replaceCurrentItemWithPlayerItem:nil];
  SB_LOG(INFO) << "[ABHIJEET][SEEK] shutdownPlayer item replaced" << ABH_THR();
  _player = nil;
  [_playerView removeFromSuperview];
}

- (void)removePlayerNotifications {
  // [ABHIJEET] PROBE: remove the log-only observer and timer.
  if (_abhObsToken) {
    [_player removeTimeObserver:_abhObsToken];
    _abhObsToken = nil;
  }
  if (_abhMainTimer) {
    dispatch_source_cancel(_abhMainTimer);
    _abhMainTimer = nil;
  }
  if (_abhPollTimer) {  // [ABHIJEET] PROBE (verify)
    dispatch_source_cancel(_abhPollTimer);
    _abhPollTimer = nil;
  }
  [_player removeObserver:self forKeyPath:@"status"];
  [_player removeObserver:self forKeyPath:@"rate"];
  [_player removeObserver:self
               forKeyPath:@"outputObscuredDueToInsufficientExternalProtection"];
  [_player.currentItem removeObserver:self forKeyPath:@"status"];
  [[NSNotificationCenter defaultCenter]
      removeObserver:self
                name:AVPlayerItemDidPlayToEndTimeNotification
              object:_player.currentItem];
  [[NSNotificationCenter defaultCenter]
      removeObserver:self
                name:AVPlayerItemPlaybackStalledNotification
              object:_player.currentItem];
}

#pragma mark - AVContentKeySessionDelegate

- (void)contentKeySession:(AVContentKeySession*)session
    didProvideContentKeyRequest:(AVContentKeyRequest*)keyRequest {
  if (session == _keySession) {
    if (_drmSystem) {
      // Process the key request right away.
      [self processKeyRequest:keyRequest];
    } else {
      // Queue the key request until a DRM system is attached.
      @synchronized(_pendingKeyRequests) {
        [_pendingKeyRequests addObject:keyRequest];
      }
    }
  }
}

#pragma mark - QoE

- (void)updatePlayerInfo {
  AVPlayerItemAccessLog* accessLog = _player.currentItem.accessLog;
  NSArray<AVPlayerItemAccessLogEvent*>* events = accessLog.events;
  if (!events.count) {
    return;
  }

  float frameRate = 0;
  NSArray<AVAssetTrack*>* videoTracks =
      [_player.currentItem.asset tracksWithMediaType:AVMediaTypeVideo];
  for (AVAssetTrack* track in videoTracks) {
    if (track.nominalFrameRate > 0) {
      frameRate = track.nominalFrameRate;
      break;
    }
  }
  // TODO: For some reason, it is not always possible to get the frame rate. If
  // we do not receive one, default to a frame rate of 25 fps. This should be
  // fixed if possible.
  frameRate = frameRate ?: 25;

  NSInteger newDroppedFrames = 0;
  NSInteger newTotalFrames = 0;
  // The access log is a bit weird. It doesn't just append events to the log,
  // it actually modifies the last event in the log. It only appends events
  // under certain situations like format switches. Because of this, we need to
  // save values computed from the last event to compute incremental changes on
  // the next poll.
  for (NSUInteger i = _currentAccessLogIndex; i < events.count; i++) {
    AVPlayerItemAccessLogEvent* event = events[i];

    NSUInteger durationWatched = MAX(event.durationWatched, 0);
    NSUInteger droppedFrames = MAX(event.numberOfDroppedVideoFrames, 0);

    if (i == _currentAccessLogIndex) {
      // We must account for stats accumulated on the previous observation.
      if (droppedFrames >= _lastDroppedFrames ||
          durationWatched >= _lastDurationWatched) {
        droppedFrames -= _lastDroppedFrames;
        durationWatched -= _lastDurationWatched;
      } else {
        droppedFrames = 0;
        durationWatched = 0;
      }
    }
    _currentAccessLogIndex = i;

    _lastDroppedFrames = MAX(event.numberOfDroppedVideoFrames, 0);
    newDroppedFrames += droppedFrames;

    _lastDurationWatched = MAX(event.durationWatched, 0);
    newTotalFrames += durationWatched * frameRate;
  }
  _totalDroppedFrames += newDroppedFrames;
  _totalFrames += newTotalFrames;

  CGSize naturalSize = _player.currentItem.presentationSize;
  _frameWidth = naturalSize.width;
  _frameHeight = naturalSize.height;
}

@end

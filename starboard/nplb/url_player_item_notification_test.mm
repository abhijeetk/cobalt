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
#import <UIKit/UIKit.h>
#include <unistd.h>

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
// rest of the URL player state is written. The last tests check how the URL
// player handles AVPlayer changing its own rate.

// Reports a player error the way the URL player does when AVPlayer or its item
// fails, which a test cannot make AVFoundation do on cue.
@interface SBDApplicationPlayer (UrlPlayerItemNotificationTest)
- (void)updatePlayerError:(SbPlayerError)error message:(NSString*)message;
@end

namespace nplb {
namespace {

// Bundled by //starboard/nplb:url_player_test_data.
const char kFixturePath[] = "test/starboard/nplb/url_player/bear-1280x720.mp4";
// Microseconds.
constexpr int64_t kPrepareTimeout = 10'000'000;  // 10s
constexpr int64_t kStateTimeout = 5'000'000;     // 5s
// Longer than the URL player's minimum interval between two rate restores.
constexpr int64_t kRateRestoreInterval = 1'100'000;  // 1.1s

class SbUrlPlayerItemNotificationTest : public ::testing::Test {
 protected:
  struct StatusEvent {
    bool valid = false;
    SbPlayerState state = kSbPlayerStateInitialized;
    int ticket = SB_PLAYER_INITIAL_TICKET;
    bool on_main_thread = false;
    // AVPlayer's position and rate when the state was reported.
    double av_player_time = 0;
    float av_player_rate = 0;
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
  AVPlayerItem* GetPlayerItem() { return GetAVPlayer().currentItem; }

  // The URL player behind |player_|.
  SBDApplicationPlayer* GetApplicationPlayer() {
    return [SBDGetApplication().playerManager
        applicationPlayerForStarboardPlayer:player_];
  }

  // The AVPlayer behind the URL player. Called on the test thread, which is
  // the main thread on tvOS.
  AVPlayer* GetAVPlayer() {
    CALayer* layer = GetApplicationPlayer().view.layer;
    if (![layer isKindOfClass:[AVPlayerLayer class]]) {
      return nil;
    }
    return ((AVPlayerLayer*)layer).player;
  }

  // Waits for the application to be active, creates the player, seeks to 0,
  // waits for Presenting, and asks for playback at rate 1. Right after the
  // test app launches, it is not active yet, and the URL player keeps AVPlayer
  // paused until it is.
  void StartPlaying() {
    ASSERT_TRUE(WaitForApplicationActive(kPrepareTimeout))
        << "The application did not become active.";
    ASSERT_NO_FATAL_FAILURE(CreatePlayerAndWaitForInitialized());
    SbPlayerSeek(player_, 0, SB_PLAYER_INITIAL_TICKET + 1);
    ASSERT_TRUE(WaitForState(kSbPlayerStatePresenting, kStateTimeout).valid)
        << "The seek did not complete.";
    ASSERT_TRUE(SbPlayerSetPlaybackRate(player_, 1.0));
    ASSERT_TRUE(WaitForAVPlayerRate(1.0, kStateTimeout))
        << "AVPlayer did not start playing.";
  }

  // Pumps the main loop until AVPlayer.rate is |rate|. Returns false if it
  // is not within |timeout|.
  bool WaitForAVPlayerRate(float rate, int64_t timeout) {
    const int64_t wait_end = starboard::CurrentMonotonicTime() + timeout;
    while (GetAVPlayer().rate != rate) {
      if (starboard::CurrentMonotonicTime() >= wait_end) {
        return false;
      }
      PumpMainLoop(10'000);  // 10ms
    }
    return true;
  }

  // Pumps the main loop until the application is active. Returns false if it
  // is not within |timeout|.
  static bool WaitForApplicationActive(int64_t timeout) {
    const int64_t wait_end = starboard::CurrentMonotonicTime() + timeout;
    while (UIApplication.sharedApplication.applicationState !=
           UIApplicationStateActive) {
      if (starboard::CurrentMonotonicTime() >= wait_end) {
        return false;
      }
      PumpMainLoop(10'000);  // 10ms
    }
    return true;
  }

  // Pumps the main loop for |duration| microseconds.
  static void PumpMainLoop(int64_t duration) {
    starboard::RunTestBlockingAction([duration] { usleep(duration); });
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
    auto* test = static_cast<SbUrlPlayerItemNotificationTest*>(context);
    if (event.on_main_thread && SbPlayerIsValid(test->player_)) {
      AVPlayer* av_player = test->GetAVPlayer();
      event.av_player_time = CMTimeGetSeconds(av_player.currentTime);
      event.av_player_rate = av_player.rate;
    }
    SB_LOG(INFO) << "URL player state " << state << " ticket " << ticket
                 << " on_main_thread " << event.on_main_thread;
    test->status_events_.Put(event);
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

// A stall after the player has presented is an underflow during playback. It
// is reported as Prerolling, and Presenting is reported again once AVPlayer
// can continue. The fixture is a local file, so playback can continue at once.
TEST_F(SbUrlPlayerItemNotificationTest,
       PlaybackStalledAfterPresentingReportsPresentingWhenPlaybackCanContinue) {
  ASSERT_NO_FATAL_FAILURE(CreatePlayerAndWaitForInitialized());
  constexpr int kSeekTicket = SB_PLAYER_INITIAL_TICKET + 1;
  SbPlayerSeek(player_, 0, kSeekTicket);
  ASSERT_TRUE(WaitForState(kSbPlayerStatePresenting, kStateTimeout).valid)
      << "The seek did not complete.";
  AVPlayerItem* item = GetPlayerItem();
  ASSERT_TRUE(item != nil);

  PostFromBackgroundQueue(AVPlayerItemPlaybackStalledNotification, item);

  const StatusEvent prerolling =
      WaitForState(kSbPlayerStatePrerolling, kStateTimeout);
  ASSERT_TRUE(prerolling.valid) << "The stall was not reported as Prerolling.";
  EXPECT_EQ(prerolling.ticket, kSeekTicket);
  const StatusEvent presenting =
      WaitForState(kSbPlayerStatePresenting, kStateTimeout);
  ASSERT_TRUE(presenting.valid) << "The end of the stall was not reported.";
  EXPECT_EQ(presenting.ticket, kSeekTicket);
  EXPECT_TRUE(presenting.on_main_thread);
}

// Before the player has presented, the pipeline is still waiting for the
// seek's Presenting, so a stall does not report one of its own.
TEST_F(SbUrlPlayerItemNotificationTest,
       PlaybackStalledBeforePresentingDoesNotReportPresenting) {
  ASSERT_NO_FATAL_FAILURE(CreatePlayerAndWaitForInitialized());
  AVPlayerItem* item = GetPlayerItem();
  ASSERT_TRUE(item != nil);

  PostFromBackgroundQueue(AVPlayerItemPlaybackStalledNotification, item);

  ASSERT_TRUE(WaitForState(kSbPlayerStatePrerolling, kStateTimeout).valid)
      << "The stall was not reported as Prerolling.";
  constexpr int64_t kNoPresentingTimeout = 1'000'000;  // 1s
  EXPECT_FALSE(
      WaitForState(kSbPlayerStatePresenting, kNoPresentingTimeout).valid)
      << "A stall before the first seek reported Presenting.";
}

// Once the item has ended, a late stall notification is not an underflow:
// Prerolling would tell the pipeline that playback is waiting for data again.
TEST_F(SbUrlPlayerItemNotificationTest, PlaybackStalledAfterEndIsNotReported) {
  ASSERT_NO_FATAL_FAILURE(CreatePlayerAndWaitForInitialized());
  SbPlayerSeek(player_, 0, SB_PLAYER_INITIAL_TICKET + 1);
  ASSERT_TRUE(WaitForState(kSbPlayerStatePresenting, kStateTimeout).valid)
      << "The seek did not complete.";
  AVPlayerItem* item = GetPlayerItem();
  ASSERT_TRUE(item != nil);
  PostFromBackgroundQueue(AVPlayerItemDidPlayToEndTimeNotification, item);
  ASSERT_TRUE(WaitForState(kSbPlayerStateEndOfStream, kStateTimeout).valid)
      << "The end of the item was not reported.";

  PostFromBackgroundQueue(AVPlayerItemPlaybackStalledNotification, item);

  constexpr int64_t kNoPrerollingTimeout = 1'000'000;  // 1s
  EXPECT_FALSE(
      WaitForState(kSbPlayerStatePrerolling, kNoPrerollingTimeout).valid)
      << "A stall after the end of the item was reported as Prerolling.";
}

// After an error, the player stays in error: a late stall notification must
// not report a state, which would also clear the error.
TEST_F(SbUrlPlayerItemNotificationTest,
       PlaybackStalledAfterErrorIsNotReported) {
  ASSERT_NO_FATAL_FAILURE(CreatePlayerAndWaitForInitialized());
  SbPlayerSeek(player_, 0, SB_PLAYER_INITIAL_TICKET + 1);
  ASSERT_TRUE(WaitForState(kSbPlayerStatePresenting, kStateTimeout).valid)
      << "The seek did not complete.";
  AVPlayerItem* item = GetPlayerItem();
  ASSERT_TRUE(item != nil);
  [GetApplicationPlayer() updatePlayerError:kSbPlayerErrorDecode
                                    message:@"Test error"];

  PostFromBackgroundQueue(AVPlayerItemPlaybackStalledNotification, item);

  constexpr int64_t kNoPrerollingTimeout = 1'000'000;  // 1s
  EXPECT_FALSE(
      WaitForState(kSbPlayerStatePrerolling, kNoPrerollingTimeout).valid)
      << "A stall after an error was reported as Prerolling.";
}

// AVPlayer can set its own rate to 0 while Chromium still asks for playback:
// on the simulator after about 86 s of stall, and right after starting. No
// SbPlayer state reports a pause, so the page would wait forever. The URL
// player asks AVPlayer for the requested rate again.
TEST_F(SbUrlPlayerItemNotificationTest,
       PauseNotRequestedRestoresRequestedRate) {
  ASSERT_NO_FATAL_FAILURE(StartPlaying());
  // AVPlayer may have paused itself while starting, and had its rate restored:
  // a second restore within the minimum interval would not happen.
  PumpMainLoop(kRateRestoreInterval);

  // Behind the URL player, the way AVPlayer pauses itself.
  GetAVPlayer().rate = 0;

  EXPECT_TRUE(WaitForAVPlayerRate(1.0, kStateTimeout))
      << "A pause Chromium did not ask for was not undone.";
}

TEST_F(SbUrlPlayerItemNotificationTest, RequestedPauseIsKept) {
  ASSERT_NO_FATAL_FAILURE(StartPlaying());

  ASSERT_TRUE(SbPlayerSetPlaybackRate(player_, 0.0));
  ASSERT_TRUE(WaitForAVPlayerRate(0.0, kStateTimeout));

  PumpMainLoop(1'000'000);  // 1s
  EXPECT_EQ(GetAVPlayer().rate, 0.0f)
      << "A pause Chromium asked for was undone.";
}

TEST_F(SbUrlPlayerItemNotificationTest, PauseAtEndOfStreamIsKept) {
  ASSERT_NO_FATAL_FAILURE(StartPlaying());

  // The fixture is about 2.7 s long.
  constexpr int64_t kEndTimeout = 10'000'000;  // 10s
  ASSERT_TRUE(WaitForState(kSbPlayerStateEndOfStream, kEndTimeout).valid)
      << "Playback did not reach the end.";

  PumpMainLoop(1'000'000);  // 1s
  EXPECT_EQ(GetAVPlayer().rate, 0.0f)
      << "AVPlayer was asked to play again after the end of the stream.";
}

// AVPlayer completes a seek with finished == NO when something interrupts it,
// for instance -cancelPendingSeeks. Unless a newer seek replaced it, the seek
// has not reached its target, and must not be reported as complete there.
TEST_F(SbUrlPlayerItemNotificationTest, InterruptedSeekIsReportedAtItsTarget) {
  ASSERT_NO_FATAL_FAILURE(CreatePlayerAndWaitForInitialized());
  AVPlayerItem* item = GetPlayerItem();
  ASSERT_TRUE(item != nil);
  constexpr int kSeekTicket = SB_PLAYER_INITIAL_TICKET + 1;
  constexpr int64_t kSeekTarget = 1'000'000;  // 1s

  SbPlayerSeek(player_, kSeekTarget, kSeekTicket);
  // SbPlayerSeek starts the AVPlayer seek from a block on the main queue. This
  // block runs right after that one, and interrupts the seek.
  dispatch_async(dispatch_get_main_queue(), ^{
    [item cancelPendingSeeks];
  });

  const StatusEvent presenting =
      WaitForState(kSbPlayerStatePresenting, kStateTimeout);
  ASSERT_TRUE(presenting.valid) << "The seek was never reported as complete.";
  EXPECT_EQ(presenting.ticket, kSeekTicket);
  EXPECT_NEAR(presenting.av_player_time, 1.0, 0.05)
      << "The interrupted seek was reported as complete away from its target.";
}

// To seek during playback, Chromium asks for rate 0, seeks, and asks for the
// playback rate again right away. The URL player starts the seek from a block
// on the main queue, so the rate has to take effect after it: otherwise
// AVPlayer plays on from the old position until the seek starts.
TEST_F(SbUrlPlayerItemNotificationTest, RateAskedForAfterSeekWaitsForSeek) {
  ASSERT_NO_FATAL_FAILURE(StartPlaying());
  constexpr int kSeekTicket = SB_PLAYER_INITIAL_TICKET + 2;

  ASSERT_TRUE(SbPlayerSetPlaybackRate(player_, 0.0));
  SbPlayerSeek(player_, 1'000'000, kSeekTicket);
  ASSERT_TRUE(SbPlayerSetPlaybackRate(player_, 1.0));

  const StatusEvent prerolling =
      WaitForState(kSbPlayerStatePrerolling, kStateTimeout);
  ASSERT_TRUE(prerolling.valid) << "The seek did not start.";
  EXPECT_EQ(prerolling.ticket, kSeekTicket);
  EXPECT_EQ(prerolling.av_player_rate, 0.0f)
      << "AVPlayer played before the seek started.";
  EXPECT_TRUE(WaitForAVPlayerRate(1.0, kStateTimeout))
      << "The rate asked for after the seek never took effect.";
}

}  // namespace
}  // namespace nplb

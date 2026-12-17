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

#include "starboard/tvos/shared/media/display_criteria_policy.h"

#include <algorithm>
#include <cstdint>
#include <optional>
#include <ostream>
#include <vector>

#include "testing/gtest/include/gtest/gtest.h"

namespace starboard {
namespace {

using Range = DisplayDynamicRange;

constexpr int64_t kMs = 1'000;
constexpr int64_t kSettleUs = 250 * kMs;
constexpr int64_t kClearDelayUs = 1'500 * kMs;

// Values seen on an Apple TV 4K driving a 3840x2160 display.
constexpr Size kScreen(3840, 2160);
constexpr Rect kFullScreen(0, 0, 3840, 2160);
constexpr Rect kPreview(312, 306, 1440, 809);
constexpr Rect kMiniPlayer(108, 438, 2292, 1289);

// A change the display criteria go through, as the controller would apply it
// when the desired range differs from the current one.
struct Action {
  bool operator==(const Action& other) const { return range == other.range; }

  // nullopt means the criteria are cleared.
  std::optional<Range> range;
};

void PrintTo(const Action& action, std::ostream* os) {
  if (!action.range) {
    *os << "Clear";
    return;
  }
  *os << "Apply(" << static_cast<int>(*action.range) << ")";
}

Action Apply(Range range) {
  return Action{range};
}

Action Clear() {
  return Action{std::nullopt};
}

struct TimedAction {
  int64_t time_us;
  Action action;
};

class DisplayCriteriaPolicyTest : public ::testing::Test {
 protected:
  DisplayCriteriaPolicyTest()
      : policy_(kScreen,
                DisplayCriteriaPolicy::Options{kSettleUs, kClearDelayUs}) {}

  void Create(int id, Range range) {
    policy_.OnPlayerCreated(id, range);
    Reconcile();
  }

  void SetBounds(int id, const Rect& bounds) {
    policy_.OnPlayerBoundsChanged(id, bounds, now_us_);
    Reconcile();
  }

  void Destroy(int id) {
    policy_.OnPlayerDestroyed(id, now_us_);
    Reconcile();
  }

  void SetBackgrounded(bool backgrounded) {
    policy_.SetBackgrounded(backgrounded, now_us_);
    Reconcile();
  }

  // Moves the clock forward 1 ms at a time, reconciling at each step, so
  // the test does not depend on GetNextDeadline() being right.
  void AdvanceBy(int64_t delta_us) {
    const int64_t end_us = now_us_ + delta_us;
    while (now_us_ < end_us) {
      now_us_ = std::min(now_us_ + kMs, end_us);
      Reconcile();
    }
  }

  // Moves the clock forward by jumping from deadline to deadline, as the
  // controller's timer does, to check that GetNextDeadline() is enough to
  // drive the policy.
  void AdvanceByDeadlines(int64_t delta_us) {
    const int64_t end_us = now_us_ + delta_us;
    while (true) {
      const std::optional<int64_t> deadline_us = policy_.GetNextDeadline();
      if (!deadline_us || *deadline_us > end_us) {
        now_us_ = end_us;
        Reconcile();
        return;
      }
      now_us_ = *deadline_us;
      Reconcile();
    }
  }

  // Plays a full screen player until it has set the display criteria, then
  // forgets that action so tests only see what happens next.
  void StartFullScreenPlayer(int id, Range range) {
    const int64_t start_us = now_us_;
    Create(id, range);
    SetBounds(id, kFullScreen);
    AdvanceBy(kSettleUs);
    ASSERT_EQ(actions_.size(), 1u);
    ASSERT_EQ(actions_[0].action, Apply(range));
    ASSERT_EQ(actions_[0].time_us, start_us + kSettleUs);
    actions_.clear();
  }

  // Does what the controller does: records a change whenever the desired
  // range differs from what is currently applied.
  void Reconcile() {
    const std::optional<Range> desired = policy_.GetDesiredRange(now_us_);
    if (desired != applied_) {
      applied_ = desired;
      actions_.push_back({now_us_, Action{desired}});
    }
    // A deadline that is not in the future would make the controller's timer
    // fire again immediately, forever.
    const std::optional<int64_t> deadline_us = policy_.GetNextDeadline();
    EXPECT_TRUE(!deadline_us || *deadline_us > now_us_)
        << "Deadline " << *deadline_us << " is not after " << now_us_;
  }

  DisplayCriteriaPolicy policy_;
  int64_t now_us_ = 0;
  std::optional<Range> applied_;
  std::vector<TimedAction> actions_;
};

TEST_F(DisplayCriteriaPolicyTest, PreviewDoesNotChangeCriteria) {
  Create(1, Range::kSdr);
  SetBounds(1, kPreview);
  AdvanceBy(5'000 * kMs);
  Destroy(1);
  AdvanceBy(5'000 * kMs);

  EXPECT_TRUE(actions_.empty());
}

TEST_F(DisplayCriteriaPolicyTest, PlayerWithoutBoundsDoesNotChangeCriteria) {
  Create(1, Range::kPq);
  AdvanceBy(5'000 * kMs);

  EXPECT_TRUE(actions_.empty());
}

TEST_F(DisplayCriteriaPolicyTest, FullScreenAppliesOnceAfterSettling) {
  Create(1, Range::kPq);
  SetBounds(1, kFullScreen);
  AdvanceBy(kSettleUs - kMs);
  EXPECT_TRUE(actions_.empty());

  AdvanceBy(5'000 * kMs);

  ASSERT_EQ(actions_.size(), 1u);
  EXPECT_EQ(actions_[0].action, Apply(Range::kPq));
  EXPECT_EQ(actions_[0].time_us, kSettleUs);
}

TEST_F(DisplayCriteriaPolicyTest, NextDeadlineIsWhenFullScreenSettles) {
  Create(1, Range::kSdr);
  SetBounds(1, kFullScreen);

  EXPECT_EQ(policy_.GetNextDeadline(), std::optional<int64_t>(kSettleUs));
}

TEST_F(DisplayCriteriaPolicyTest, BriefFullScreenFrameDoesNotApply) {
  Create(1, Range::kSdr);
  SetBounds(1, kFullScreen);
  AdvanceBy(100 * kMs);
  SetBounds(1, kPreview);
  AdvanceBy(5'000 * kMs);

  EXPECT_TRUE(actions_.empty());
}

TEST_F(DisplayCriteriaPolicyTest, GrowAnimationAppliesOnceAfterSettling) {
  // Frames from a mini player growing back to full screen, 20 ms apart.
  const Rect kFrames[] = {
      {104, 421, 2352, 1324}, {63, 254, 2943, 1656}, {28, 112, 3442, 1936},
      {9, 37, 3710, 2087},    {1, 3, 3828, 2153},    {0, 0, 3839, 2159},
  };
  Create(1, Range::kSdr);
  SetBounds(1, kMiniPlayer);
  for (const Rect& frame : kFrames) {
    AdvanceBy(20 * kMs);
    SetBounds(1, frame);
  }
  AdvanceBy(20 * kMs);
  SetBounds(1, kFullScreen);
  const int64_t full_screen_us = now_us_;
  AdvanceBy(5'000 * kMs);

  ASSERT_EQ(actions_.size(), 1u);
  EXPECT_EQ(actions_[0].action, Apply(Range::kSdr));
  EXPECT_EQ(actions_[0].time_us, full_screen_us + kSettleUs);
}

TEST_F(DisplayCriteriaPolicyTest, PromotedPlayerThatShrinksKeepsCriteria) {
  // YouTube replaces the player when it goes to the mini player, but a
  // player that shrinks itself must not switch modes on every frame.
  StartFullScreenPlayer(1, Range::kPq);

  SetBounds(1, kMiniPlayer);
  AdvanceBy(10'000 * kMs);

  EXPECT_TRUE(actions_.empty());
}

TEST_F(DisplayCriteriaPolicyTest, PreviewDuringFullScreenPlaybackIsIgnored) {
  StartFullScreenPlayer(1, Range::kPq);

  Create(2, Range::kSdr);
  SetBounds(2, kPreview);
  AdvanceBy(3'000 * kMs);
  Destroy(2);
  AdvanceBy(5'000 * kMs);

  EXPECT_TRUE(actions_.empty());
}

TEST_F(DisplayCriteriaPolicyTest, ClearsAfterDelayWhenLastPlayerIsDestroyed) {
  StartFullScreenPlayer(1, Range::kPq);

  const int64_t destroyed_us = now_us_;
  Destroy(1);
  AdvanceBy(kClearDelayUs - kMs);
  EXPECT_TRUE(actions_.empty());

  AdvanceBy(5'000 * kMs);

  ASSERT_EQ(actions_.size(), 1u);
  EXPECT_EQ(actions_[0].action, Clear());
  EXPECT_EQ(actions_[0].time_us, destroyed_us + kClearDelayUs);
}

TEST_F(DisplayCriteriaPolicyTest, BackToBackPlayersWithSameRangeDoNotSwitch) {
  // An ad followed by its content: the next player arrives 30 ms later.
  StartFullScreenPlayer(1, Range::kSdr);

  Destroy(1);
  AdvanceBy(30 * kMs);
  Create(2, Range::kSdr);
  SetBounds(2, kFullScreen);
  AdvanceBy(10'000 * kMs);

  EXPECT_TRUE(actions_.empty());
}

TEST_F(DisplayCriteriaPolicyTest, BackToBackPlayersWithNewRangeSwitchOnce) {
  StartFullScreenPlayer(1, Range::kSdr);

  Destroy(1);
  AdvanceBy(30 * kMs);
  Create(2, Range::kPq);
  SetBounds(2, kFullScreen);
  const int64_t full_screen_us = now_us_;
  AdvanceBy(10'000 * kMs);

  ASSERT_EQ(actions_.size(), 1u);
  EXPECT_EQ(actions_[0].action, Apply(Range::kPq));
  EXPECT_EQ(actions_[0].time_us, full_screen_us + kSettleUs);
}

TEST_F(DisplayCriteriaPolicyTest, OverlappingPlayersUseLatestFullScreenOne) {
  // The next player becomes full screen before the previous one is
  // destroyed.
  StartFullScreenPlayer(1, Range::kSdr);

  Create(2, Range::kHlg);
  SetBounds(2, kFullScreen);
  AdvanceBy(kSettleUs);
  Destroy(1);
  AdvanceBy(10'000 * kMs);

  ASSERT_EQ(actions_.size(), 1u);
  EXPECT_EQ(actions_[0].action, Apply(Range::kHlg));
}

TEST_F(DisplayCriteriaPolicyTest, FullScreenIsJudgedAgainstCurrentScreen) {
  // 1920x1080 covers only a quarter of a 4K screen.
  Create(1, Range::kSdr);
  SetBounds(1, Rect(0, 0, 1920, 1080));
  AdvanceBy(5'000 * kMs);
  EXPECT_TRUE(actions_.empty());

  // On a 1080p output, as on the non-4K display, it is full screen.
  policy_.SetScreenSize(Size(1920, 1080), now_us_);
  const int64_t resized_us = now_us_;
  Reconcile();
  AdvanceBy(5'000 * kMs);

  ASSERT_EQ(actions_.size(), 1u);
  EXPECT_EQ(actions_[0].action, Apply(Range::kSdr));
  EXPECT_EQ(actions_[0].time_us, resized_us + kSettleUs);
}

TEST_F(DisplayCriteriaPolicyTest, DesiredRangeIsHeldDuringClearDelay) {
  StartFullScreenPlayer(1, Range::kPq);

  Destroy(1);
  AdvanceBy(kClearDelayUs / 2);

  EXPECT_EQ(policy_.GetDesiredRange(now_us_), std::optional<Range>(Range::kPq));
  EXPECT_TRUE(actions_.empty());
}

TEST_F(DisplayCriteriaPolicyTest, ClearIsPostponedWhileAnotherPlayerSettles) {
  // The next player covers the screen shortly before the clear delay ends
  // and finishes settling after it.
  StartFullScreenPlayer(1, Range::kSdr);

  Destroy(1);
  AdvanceBy(kClearDelayUs - 100 * kMs);
  Create(2, Range::kSdr);
  SetBounds(2, kFullScreen);
  AdvanceBy(10'000 * kMs);

  EXPECT_TRUE(actions_.empty());
}

TEST_F(DisplayCriteriaPolicyTest, ClearHappensIfSettlingPlayerStopsCovering) {
  StartFullScreenPlayer(1, Range::kSdr);

  const int64_t destroyed_us = now_us_;
  Destroy(1);
  AdvanceBy(kClearDelayUs - 100 * kMs);
  Create(2, Range::kSdr);
  SetBounds(2, kFullScreen);
  AdvanceBy(200 * kMs);
  // Past the clear delay, before the player settles.
  SetBounds(2, kPreview);
  const int64_t shrunk_us = now_us_;
  AdvanceBy(5'000 * kMs);

  ASSERT_EQ(actions_.size(), 1u);
  EXPECT_EQ(actions_[0].action, Clear());
  EXPECT_GT(shrunk_us, destroyed_us + kClearDelayUs);
  EXPECT_EQ(actions_[0].time_us, shrunk_us);
}

TEST_F(DisplayCriteriaPolicyTest, NextPlayerGrowingInLateDoesNotSwitch) {
  // After an ad, the content grows to full screen with an animation that
  // ends close to the end of the clear delay.
  const Rect kFrames[] = {
      {1600, 900, 640, 360}, {1200, 675, 1440, 810}, {600, 337, 2640, 1485},
      {100, 56, 3640, 2047}, {1, 1, 3838, 2158},
  };
  StartFullScreenPlayer(1, Range::kSdr);

  Destroy(1);
  AdvanceBy(kClearDelayUs - 200 * kMs);
  Create(2, Range::kSdr);
  for (const Rect& frame : kFrames) {
    SetBounds(2, frame);
    AdvanceBy(20 * kMs);
  }
  SetBounds(2, kFullScreen);
  AdvanceBy(10'000 * kMs);

  EXPECT_TRUE(actions_.empty());
}

TEST_F(DisplayCriteriaPolicyTest, BackgroundClearsImmediately) {
  StartFullScreenPlayer(1, Range::kPq);

  const int64_t backgrounded_us = now_us_;
  SetBackgrounded(true);
  AdvanceBy(10'000 * kMs);
  Destroy(1);
  AdvanceBy(10'000 * kMs);

  ASSERT_EQ(actions_.size(), 1u);
  EXPECT_EQ(actions_[0].action, Clear());
  EXPECT_EQ(actions_[0].time_us, backgrounded_us);
}

TEST_F(DisplayCriteriaPolicyTest, BackgroundDoesNotWaitForClearDelay) {
  StartFullScreenPlayer(1, Range::kPq);

  Destroy(1);
  AdvanceBy(100 * kMs);
  const int64_t backgrounded_us = now_us_;
  SetBackgrounded(true);

  ASSERT_EQ(actions_.size(), 1u);
  EXPECT_EQ(actions_[0].action, Clear());
  EXPECT_EQ(actions_[0].time_us, backgrounded_us);
  EXPECT_EQ(policy_.GetNextDeadline(), std::nullopt);
}

TEST_F(DisplayCriteriaPolicyTest, NothingIsAppliedWhileBackgrounded) {
  SetBackgrounded(true);
  Create(1, Range::kPq);
  SetBounds(1, kFullScreen);
  AdvanceBy(10'000 * kMs);

  EXPECT_TRUE(actions_.empty());
  EXPECT_EQ(policy_.GetNextDeadline(), std::nullopt);
}

TEST_F(DisplayCriteriaPolicyTest, ForegroundReappliesLivePromotedPlayer) {
  StartFullScreenPlayer(1, Range::kPq);

  SetBackgrounded(true);
  AdvanceBy(10'000 * kMs);
  const int64_t foregrounded_us = now_us_;
  SetBackgrounded(false);
  AdvanceBy(10'000 * kMs);

  ASSERT_EQ(actions_.size(), 2u);
  EXPECT_EQ(actions_[0].action, Clear());
  EXPECT_EQ(actions_[1].action, Apply(Range::kPq));
  EXPECT_EQ(actions_[1].time_us, foregrounded_us);
}

TEST_F(DisplayCriteriaPolicyTest, PlayerSettlesOnlyWhileInForeground) {
  SetBackgrounded(true);
  Create(1, Range::kPq);
  SetBounds(1, kFullScreen);
  AdvanceBy(5'000 * kMs);
  const int64_t foregrounded_us = now_us_;
  SetBackgrounded(false);
  AdvanceBy(5'000 * kMs);

  ASSERT_EQ(actions_.size(), 1u);
  EXPECT_EQ(actions_[0].action, Apply(Range::kPq));
  EXPECT_EQ(actions_[0].time_us, foregrounded_us + kSettleUs);
}

TEST_F(DisplayCriteriaPolicyTest, PlayerDestroyedInBackgroundIsNotReapplied) {
  StartFullScreenPlayer(1, Range::kPq);

  SetBackgrounded(true);
  Destroy(1);
  AdvanceBy(1'000 * kMs);
  SetBackgrounded(false);
  AdvanceBy(5'000 * kMs);

  ASSERT_EQ(actions_.size(), 1u);
  EXPECT_EQ(actions_[0].action, Clear());
}

TEST_F(DisplayCriteriaPolicyTest, SettlingPlayerDestroyedAfterClearDelay) {
  StartFullScreenPlayer(1, Range::kSdr);

  Destroy(1);
  AdvanceBy(kClearDelayUs - 100 * kMs);
  Create(2, Range::kSdr);
  SetBounds(2, kFullScreen);
  AdvanceBy(200 * kMs);
  // Past the clear delay, before the player settles.
  const int64_t destroyed_us = now_us_;
  Destroy(2);
  AdvanceBy(5'000 * kMs);

  ASSERT_EQ(actions_.size(), 1u);
  EXPECT_EQ(actions_[0].action, Clear());
  EXPECT_EQ(actions_[0].time_us, destroyed_us);
}

TEST_F(DisplayCriteriaPolicyTest, ClearDelayStartsFromLastPromotedPlayer) {
  StartFullScreenPlayer(1, Range::kSdr);

  Destroy(1);
  AdvanceBy(100 * kMs);
  Create(2, Range::kSdr);
  SetBounds(2, kFullScreen);
  AdvanceBy(5'000 * kMs);
  const int64_t destroyed_us = now_us_;
  Destroy(2);
  AdvanceBy(5'000 * kMs);

  ASSERT_EQ(actions_.size(), 1u);
  EXPECT_EQ(actions_[0].action, Clear());
  EXPECT_EQ(actions_[0].time_us, destroyed_us + kClearDelayUs);
}

TEST_F(DisplayCriteriaPolicyTest, LaterOfPlayersSettlingTogetherWins) {
  // Both players settle within the same reconcile. Player 1 covered the
  // screen last, so it decides even though player 2 has the larger id.
  Create(1, Range::kSdr);
  Create(2, Range::kPq);
  SetBounds(2, kFullScreen);
  now_us_ += kMs / 2;
  SetBounds(1, kFullScreen);
  AdvanceBy(5'000 * kMs);

  ASSERT_EQ(actions_.size(), 1u);
  EXPECT_EQ(actions_[0].action, Apply(Range::kSdr));
}

TEST_F(DisplayCriteriaPolicyTest, DeadlinesAloneDriveFullScreenPlayback) {
  Create(1, Range::kPq);
  SetBounds(1, kFullScreen);
  AdvanceByDeadlines(5'000 * kMs);
  const int64_t destroyed_us = now_us_;
  Destroy(1);
  AdvanceByDeadlines(5'000 * kMs);

  ASSERT_EQ(actions_.size(), 2u);
  EXPECT_EQ(actions_[0].action, Apply(Range::kPq));
  EXPECT_EQ(actions_[0].time_us, kSettleUs);
  EXPECT_EQ(actions_[1].action, Clear());
  EXPECT_EQ(actions_[1].time_us, destroyed_us + kClearDelayUs);
}

TEST_F(DisplayCriteriaPolicyTest, DeadlinesAloneDriveLateHandoff) {
  // The next player covers the screen just before the clear delay ends.
  Create(1, Range::kSdr);
  SetBounds(1, kFullScreen);
  AdvanceByDeadlines(5'000 * kMs);
  Destroy(1);
  AdvanceByDeadlines(kClearDelayUs - 100 * kMs);
  Create(2, Range::kPq);
  SetBounds(2, kFullScreen);
  const int64_t full_screen_us = now_us_;
  AdvanceByDeadlines(5'000 * kMs);

  ASSERT_EQ(actions_.size(), 2u);
  EXPECT_EQ(actions_[0].action, Apply(Range::kSdr));
  EXPECT_EQ(actions_[1].action, Apply(Range::kPq));
  EXPECT_EQ(actions_[1].time_us, full_screen_us + kSettleUs);
}

TEST_F(DisplayCriteriaPolicyTest, RepeatedForegroundStateDoesNotRestartSettle) {
  // The controller passes the application state on every update.
  Create(1, Range::kPq);
  SetBounds(1, kFullScreen);
  const int64_t full_screen_us = now_us_;
  for (int i = 0; i < 40; ++i) {
    AdvanceBy(10 * kMs);
    SetBackgrounded(false);
  }

  ASSERT_EQ(actions_.size(), 1u);
  EXPECT_EQ(actions_[0].action, Apply(Range::kPq));
  EXPECT_EQ(actions_[0].time_us, full_screen_us + kSettleUs);
}

TEST_F(DisplayCriteriaPolicyTest, UnchangedScreenSizeDoesNotRestartSettle) {
  Create(1, Range::kPq);
  SetBounds(1, kFullScreen);
  const int64_t full_screen_us = now_us_;
  for (int i = 0; i < 40; ++i) {
    AdvanceBy(10 * kMs);
    EXPECT_FALSE(policy_.SetScreenSize(kScreen, now_us_));
    Reconcile();
  }

  ASSERT_EQ(actions_.size(), 1u);
  EXPECT_EQ(actions_[0].action, Apply(Range::kPq));
  EXPECT_EQ(actions_[0].time_us, full_screen_us + kSettleUs);
}

TEST_F(DisplayCriteriaPolicyTest, ScreenSizeChangeIsReported) {
  EXPECT_FALSE(policy_.SetScreenSize(kScreen, now_us_));
  EXPECT_TRUE(policy_.SetScreenSize(Size(1920, 1080), now_us_));
  EXPECT_FALSE(policy_.SetScreenSize(Size(1920, 1080), now_us_));
}

}  // namespace
}  // namespace starboard

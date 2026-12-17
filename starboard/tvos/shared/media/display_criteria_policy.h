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

#ifndef STARBOARD_TVOS_SHARED_MEDIA_DISPLAY_CRITERIA_POLICY_H_
#define STARBOARD_TVOS_SHARED_MEDIA_DISPLAY_CRITERIA_POLICY_H_

#include <cstdint>
#include <map>
#include <optional>

#include "starboard/common/rect.h"
#include "starboard/common/size.h"

namespace starboard {

// The dynamic range requested from tvOS through
// AVDisplayManager.preferredDisplayCriteria.
enum class DisplayDynamicRange {
  kSdr,
  kPq,
  kHlg,
};

// Decides which dynamic range the app asks tvOS for through
// AVDisplayManager.preferredDisplayCriteria.
//
// tvOS has one display criteria per window, but the app can have several
// video players at once (an inline preview next to a full screen video,
// or an ad followed by its content). With "Match Dynamic Range" on, every
// change makes the TV switch modes, which blanks the screen for a few
// seconds. Only full screen playback should change the mode, which is also
// how AVPlayerViewController.appliesPreferredDisplayCriteriaAutomatically is
// documented in AVKit/AVPlayerViewController.h.
//
// Proposed rules:
// - Only a player that has covered the screen for |full_screen_settle_us|
//   is "promoted" and may decide the range. Inline previews never are. The
//   settle time is defensive: it keeps a player that covers the screen only
//   briefly from switching modes.
// - A promoted player stays promoted for the rest of its life, so a player
//   that shrinks or grows does not switch modes on every animation frame.
//   YouTube replaces the player when it leaves full screen, so in practice
//   leaving full screen ends with the destruction of a promoted player.
// - The most recently promoted live player decides the range.
// - When no promoted player is left, the last range is held for
//   |clear_delay_us| and then dropped. A player promoted within that delay
//   takes over, so back-to-back players (an ad then its content) do not
//   switch through the default mode. The delay is extended while another
//   player covers the screen and is still settling.
// - While the app is in the background, no range is desired at all.
//
// This class holds no Apple APIs, threads or timers. The caller passes the
// time, asks for the desired range after every event and at
// GetNextDeadline(), and applies it if it differs from what tvOS has.
class DisplayCriteriaPolicy {
 public:
  struct Options {
    int64_t full_screen_settle_us = 250'000;
    int64_t clear_delay_us = 1'500'000;
  };

  DisplayCriteriaPolicy(const Size& screen_size, const Options& options);
  explicit DisplayCriteriaPolicy(const Size& screen_size);

  DisplayCriteriaPolicy(const DisplayCriteriaPolicy&) = delete;
  DisplayCriteriaPolicy& operator=(const DisplayCriteriaPolicy&) = delete;

  // |screen_size| and all bounds are in pixels. Returns whether the size
  // changed. Setting the current size again does nothing.
  bool SetScreenSize(const Size& screen_size, int64_t now_us);
  // Setting the current state again does nothing, so the caller can pass the
  // application state on every update.
  void SetBackgrounded(bool backgrounded, int64_t now_us);

  void OnPlayerCreated(int player_id, DisplayDynamicRange range);
  void OnPlayerBoundsChanged(int player_id, const Rect& bounds, int64_t now_us);
  void OnPlayerDestroyed(int player_id, int64_t now_us);

  // Returns the range the display should be asked for at |now_us|, or
  // nullopt for the display's default mode. Call it after every event above
  // and when GetNextDeadline() is reached.
  std::optional<DisplayDynamicRange> GetDesiredRange(int64_t now_us);

  // The earliest time at which GetDesiredRange() can change without any new
  // event, or nullopt if there is none. Only valid right after a call to
  // GetDesiredRange(), which promotes the players that have settled.
  std::optional<int64_t> GetNextDeadline() const;

  // The id of the live player that decides the range, which is the one
  // promoted most recently, or nullopt if no player is promoted. This is
  // meant for logging.
  std::optional<int> GetDecidingPlayerId() const;

  // Whether |bounds| cover the whole screen, which is what starts the settle
  // timer of a player. This is meant for logging.
  bool CoversScreen(const Rect& bounds) const;

 private:
  struct Player {
    DisplayDynamicRange range;
    Rect bounds;
    // When the player started to cover the screen without interruption, or
    // nullopt if it does not cover the screen now.
    std::optional<int64_t> full_screen_since_us;
    // Order in which the player was promoted, or nullopt if it has not been.
    // A larger value means a more recent promotion.
    std::optional<int64_t> promotion_order;

    // Whether the player covers the screen but is not promoted yet.
    bool IsSettling() const {
      return !promotion_order && full_screen_since_us.has_value();
    }
  };

  // Starts or stops the settle timer of an unpromoted |player| according to
  // its bounds and the current screen size.
  void UpdateFullScreenState(Player& player, int64_t now_us) const;
  // Promotes every player that has covered the screen for long enough.
  void PromoteSettledPlayers(int64_t now_us);
  // The live player promoted most recently, or end() if there is none.
  std::map<int, Player>::const_iterator GetLatestPromotedPlayer() const;
  // Whether an unpromoted player covers the screen and is still settling.
  bool IsAnyPlayerSettling() const;

  Size screen_size_;
  const Options options_;
  bool backgrounded_ = false;
  std::map<int, Player> players_;
  int64_t next_promotion_order_ = 0;
  // The range last decided by a promoted player, held after the last
  // promoted player is gone until |clear_deadline_us_|.
  std::optional<DisplayDynamicRange> held_range_;
  std::optional<int64_t> clear_deadline_us_;
};

}  // namespace starboard

#endif  // STARBOARD_TVOS_SHARED_MEDIA_DISPLAY_CRITERIA_POLICY_H_

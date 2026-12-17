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
#include <vector>

namespace starboard {

DisplayCriteriaPolicy::DisplayCriteriaPolicy(const Size& screen_size,
                                             const Options& options)
    : screen_size_(screen_size), options_(options) {}

DisplayCriteriaPolicy::DisplayCriteriaPolicy(const Size& screen_size)
    : DisplayCriteriaPolicy(screen_size, Options()) {}

bool DisplayCriteriaPolicy::SetScreenSize(const Size& screen_size,
                                          int64_t now_us) {
  if (screen_size == screen_size_) {
    return false;
  }
  screen_size_ = screen_size;
  for (auto& [id, player] : players_) {
    UpdateFullScreenState(player, now_us);
  }
  return true;
}

void DisplayCriteriaPolicy::OnPlayerCreated(int player_id,
                                            DisplayDynamicRange range) {
  // A new player has no bounds yet, so it cannot be full screen. Its view
  // does start at the screen size, but Cobalt sets the bounds of every player
  // right after creating it. A player whose bounds are never set never
  // changes the display mode.
  players_[player_id] = Player{range, Rect(), std::nullopt, std::nullopt};
}

void DisplayCriteriaPolicy::OnPlayerBoundsChanged(int player_id,
                                                  const Rect& bounds,
                                                  int64_t now_us) {
  auto it = players_.find(player_id);
  if (it == players_.end()) {
    return;
  }
  it->second.bounds = bounds;
  UpdateFullScreenState(it->second, now_us);
}

void DisplayCriteriaPolicy::SetBackgrounded(bool backgrounded, int64_t now_us) {
  if (backgrounded == backgrounded_) {
    return;
  }
  backgrounded_ = backgrounded;
  if (backgrounded_) {
    // Nothing is held for later: the display goes back to its default mode
    // right away, and timers may not run while the app is suspended.
    held_range_.reset();
    clear_deadline_us_.reset();
    return;
  }
  // Players only settle while the app is visible, so a player that covered
  // the screen in the background starts settling now.
  for (auto& [id, player] : players_) {
    if (!player.promotion_order && player.full_screen_since_us) {
      player.full_screen_since_us = now_us;
    }
  }
}

void DisplayCriteriaPolicy::OnPlayerDestroyed(int player_id, int64_t now_us) {
  auto it = players_.find(player_id);
  if (it == players_.end()) {
    return;
  }
  const bool was_promoted = it->second.promotion_order.has_value();
  players_.erase(it);

  // Losing the last promoted player starts the clear delay. Losing an
  // unpromoted one (an inline preview) never affects the criteria.
  if (was_promoted && GetLatestPromotedPlayer() == players_.end() &&
      held_range_) {
    clear_deadline_us_ = now_us + options_.clear_delay_us;
  }
}

std::optional<DisplayDynamicRange> DisplayCriteriaPolicy::GetDesiredRange(
    int64_t now_us) {
  if (backgrounded_) {
    return std::nullopt;
  }

  PromoteSettledPlayers(now_us);

  auto latest = GetLatestPromotedPlayer();
  if (latest != players_.end()) {
    clear_deadline_us_.reset();
    held_range_ = latest->second.range;
    return held_range_;
  }
  // The held range is dropped once the clear delay is over, unless another
  // player is about to be promoted: dropping it now would switch modes twice.
  if (held_range_ && clear_deadline_us_ && now_us >= *clear_deadline_us_ &&
      !IsAnyPlayerSettling()) {
    clear_deadline_us_.reset();
    held_range_.reset();
  }
  return held_range_;
}

std::optional<int64_t> DisplayCriteriaPolicy::GetNextDeadline() const {
  std::optional<int64_t> deadline;
  auto consider = [&deadline](int64_t time_us) {
    deadline = deadline ? std::min(*deadline, time_us) : time_us;
  };

  if (backgrounded_) {
    // Nothing is desired in the background, whatever happens to players.
    return std::nullopt;
  }
  for (const auto& [id, player] : players_) {
    if (!player.promotion_order && player.full_screen_since_us) {
      consider(*player.full_screen_since_us + options_.full_screen_settle_us);
    }
  }
  // While a player settles, the clear waits for it: its settle deadline above
  // is when the clear may happen. Considering the clear deadline as well would
  // return a past time once it has passed.
  if (held_range_ && clear_deadline_us_ && !IsAnyPlayerSettling()) {
    consider(*clear_deadline_us_);
  }
  return deadline;
}

bool DisplayCriteriaPolicy::IsAnyPlayerSettling() const {
  return std::any_of(players_.begin(), players_.end(), [](const auto& entry) {
    return !entry.second.promotion_order &&
           entry.second.full_screen_since_us.has_value();
  });
}

bool DisplayCriteriaPolicy::CoversScreen(const Rect& bounds) const {
  if (bounds.IsEmpty() || screen_size_.IsEmpty()) {
    return false;
  }
  return bounds.x <= 0 && bounds.y <= 0 &&
         bounds.x + bounds.size.width >= screen_size_.width &&
         bounds.y + bounds.size.height >= screen_size_.height;
}

void DisplayCriteriaPolicy::UpdateFullScreenState(Player& player,
                                                  int64_t now_us) const {
  if (player.promotion_order) {
    // Promotion is permanent for the life of the player.
    return;
  }
  if (!CoversScreen(player.bounds)) {
    player.full_screen_since_us.reset();
  } else if (!player.full_screen_since_us) {
    player.full_screen_since_us = now_us;
  }
}

void DisplayCriteriaPolicy::PromoteSettledPlayers(int64_t now_us) {
  // Promote in the order the players became full screen, so the one that
  // settled last is the latest promoted one even when several settle at once.
  std::vector<Player*> settled;
  for (auto& [id, player] : players_) {
    if (!player.promotion_order && player.full_screen_since_us &&
        now_us - *player.full_screen_since_us >=
            options_.full_screen_settle_us) {
      settled.push_back(&player);
    }
  }
  std::stable_sort(settled.begin(), settled.end(),
                   [](const Player* a, const Player* b) {
                     return *a->full_screen_since_us < *b->full_screen_since_us;
                   });
  for (Player* player : settled) {
    player->promotion_order = next_promotion_order_++;
  }
}

std::optional<int> DisplayCriteriaPolicy::GetDecidingPlayerId() const {
  auto latest = GetLatestPromotedPlayer();
  if (latest == players_.end()) {
    return std::nullopt;
  }
  return latest->first;
}

std::map<int, DisplayCriteriaPolicy::Player>::const_iterator
DisplayCriteriaPolicy::GetLatestPromotedPlayer() const {
  auto latest = players_.end();
  for (auto it = players_.begin(); it != players_.end(); ++it) {
    if (it->second.promotion_order &&
        (latest == players_.end() ||
         *it->second.promotion_order > *latest->second.promotion_order)) {
      latest = it;
    }
  }
  return latest;
}

}  // namespace starboard

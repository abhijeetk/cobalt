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

#ifndef STARBOARD_TVOS_SHARED_MEDIA_DISPLAY_CRITERIA_CONTROLLER_H_
#define STARBOARD_TVOS_SHARED_MEDIA_DISPLAY_CRITERIA_CONTROLLER_H_

#import <AVFoundation/AVFoundation.h>

#include <atomic>
#include <cstdint>
#include <map>
#include <mutex>
#include <optional>
#include <set>

#include "starboard/common/rect.h"
#include "starboard/common/size.h"
#include "starboard/media.h"
#include "starboard/tvos/shared/media/display_criteria_policy.h"

namespace starboard {

// Applies the decisions of DisplayCriteriaPolicy to
// AVDisplayManager.preferredDisplayCriteria for all video players of the
// process.
//
// The public methods can be called from any thread other than the main
// thread. They post the event to the main thread with dispatch_async. Only
// AddPlayer() can wait for the main thread, the first time a range is seen,
// to build its AVDisplayCriteria. All policy state and all AVDisplayManager
// calls live on the main thread.
//
// All calls for one player must come from the same thread, as they do from
// the player's worker thread, so that its events reach the main thread in
// order: bounds posted before the player is added would be dropped.
class DisplayCriteriaController {
 public:
  static DisplayCriteriaController* GetInstance();

  DisplayCriteriaController(const DisplayCriteriaController&) = delete;
  DisplayCriteriaController& operator=(const DisplayCriteriaController&) =
      delete;

  // Registers a new player playing content with |transfer_id| and returns its
  // id. This also makes sure the AVDisplayCriteria for the content's range is
  // built, which waits for the main thread, so it must not be called on the
  // main thread.
  int AddPlayer(SbMediaTransferId transfer_id);
  // |bounds| are in pixels.
  void SetPlayerBounds(int player_id, const Rect& bounds);
  void RemovePlayer(int player_id);

 private:
  DisplayCriteriaController();
  ~DisplayCriteriaController() = delete;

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

}  // namespace starboard

#endif  // STARBOARD_TVOS_SHARED_MEDIA_DISPLAY_CRITERIA_CONTROLLER_H_

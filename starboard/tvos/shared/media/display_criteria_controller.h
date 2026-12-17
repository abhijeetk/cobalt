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

#include "starboard/common/rect.h"
#include "starboard/media.h"

namespace starboard {

// Applies the decisions of DisplayCriteriaPolicy to
// AVDisplayManager.preferredDisplayCriteria for the players that report to
// it, which are the AVSBVideoRenderer players. The URL player
// (SBDApplicationPlayer) does not report to it and never sets display
// criteria.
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
  // Holds the state and the Objective-C++ parts, in the .mm file.
  class Impl;

  DisplayCriteriaController();
  ~DisplayCriteriaController() = delete;

  Impl* const impl_;
};

}  // namespace starboard

#endif  // STARBOARD_TVOS_SHARED_MEDIA_DISPLAY_CRITERIA_CONTROLLER_H_

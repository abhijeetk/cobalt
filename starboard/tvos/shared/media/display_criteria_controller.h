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

#include "starboard/media.h"

namespace starboard {

// Sets AVDisplayManager.preferredDisplayCriteria for AVSBVideoRenderer
// players. With "Match Dynamic Range" on, every change makes the TV switch
// modes, which blanks the screen for a few seconds, so only full screen
// players set the criteria:
// - A player that covers the screen acquires the criteria for its content.
//   The newest player that acquired them decides.
// - When the last such player is released, the criteria are cleared 2 s
//   later, unless another player acquires them first (an ad followed by its
//   content, or the next video).
// - The criteria are cleared while the app is in the background.

// Builds the criteria for |transfer_id| once. This waits for the main thread,
// so it must not be called on the main thread.
void PrepareDisplayCriteria(SbMediaTransferId transfer_id);

// Main thread only.
void AcquireDisplayCriteria(const void* player, SbMediaTransferId transfer_id);
// Main thread only. Can be called for any player: it does nothing if
// |player| did not acquire the criteria.
void ReleaseDisplayCriteria(const void* player);

}  // namespace starboard

#endif  // STARBOARD_TVOS_SHARED_MEDIA_DISPLAY_CRITERIA_CONTROLLER_H_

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

#import <Foundation/Foundation.h>
#include <pthread.h>  // [ABHIJEET] PROBE
#include <time.h>     // [ABHIJEET] PROBE

#include "starboard/common/log.h"
#include "starboard/player.h"
#import "starboard/tvos/shared/media/application_player.h"
#import "starboard/tvos/shared/media/player_manager.h"
#import "starboard/tvos/shared/starboard_application.h"

void SbUrlPlayerGetExtraInfo(SbPlayer player,
                             SbUrlPlayerExtraInfo* out_url_player_info) {
  if (!player) {
    return;
  }
  if (!out_url_player_info) {
    return;
  }
  @autoreleasepool {
    SBDPlayerManager* playerManager = SBDGetApplication().playerManager;
    SB_DCHECK([playerManager isUrlPlayer:player]);
    SBDApplicationPlayer* applicationPlayer =
        [playerManager applicationPlayerForStarboardPlayer:player];
    // [ABHIJEET] PROBE: time the loadedTimeRanges read.
    const uint64_t abh0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000;
    NSRange bufferRange = applicationPlayer.bufferRange;
    const uint64_t abh1 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000;
    static int abhCalls = 0;
    if (abh1 - abh0 > 1000 || (++abhCalls % 50) == 0) {
      SB_LOG(INFO) << "[ABHIJEET][SEEK] PROBE extrainfo bufferRange_us="
                   << (abh1 - abh0) << " start_us=" << bufferRange.location
                   << " len_us=" << bufferRange.length << " calls=" << abhCalls
                   << " mono_us=" << abh1
                   << " main=" << (NSThread.isMainThread ? 1 : 0)
                   << " tid=" << pthread_mach_thread_np(pthread_self());
    }
    out_url_player_info->buffer_start_timestamp = bufferRange.location;
    out_url_player_info->buffer_duration = bufferRange.length;
  }
}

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
#include <pthread.h>
#include <time.h>

#include <cstdint>
#include <limits>

#include "starboard/common/log.h"
#define ABH_US() (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000)

#include "starboard/configuration.h"
#include "starboard/player.h"
#include "starboard/shared/starboard/player/player_internal.h"
#import "starboard/tvos/shared/media/application_player.h"
#import "starboard/tvos/shared/media/player_manager.h"
#import "starboard/tvos/shared/starboard_application.h"

// [ABHIJEET] PROBE: implemented in application_player.mm.
@interface SBDApplicationPlayer (AbhProbe)
- (void)abhProbeGetInfo;
@end

namespace {

// Converts a POSIX microseconds timestamp to a Windows microseconds timestamp.
SB_C_FORCE_INLINE int64_t PosixTimeToWindowsTime(int64_t posix_time) {
  // Add number of microseconds since Jan 1, 1601 (UTC) until Jan 1, 1970 (UTC).
  return posix_time + 11644473600000000ULL;
}

}  // namespace

void SbPlayerGetInfo(SbPlayer player, SbPlayerInfo* out_player_info) {
  if (!player) {
    return;
  }
  if (!out_player_info) {
    return;
  }
  @autoreleasepool {
    SBDPlayerManager* playerManager = SBDGetApplication().playerManager;
    if ([playerManager isUrlPlayer:player]) {
      // Url player process
      SBDApplicationPlayer* applicationPlayer =
          [playerManager applicationPlayerForStarboardPlayer:player];

      [applicationPlayer abhProbeGetInfo];  // [ABHIJEET] PROBE
      const uint64_t abh0 = ABH_US();
      out_player_info->current_media_timestamp =
          applicationPlayer.currentMediaTime;
      const uint64_t abh1 = ABH_US();

      if (applicationPlayer.duration == NSIntegerMax) {
        out_player_info->duration = std::numeric_limits<int64_t>::max();
      } else {
        out_player_info->duration = applicationPlayer.duration;
      }

      out_player_info->frame_width =
          static_cast<int>(applicationPlayer.frameWidth);
      out_player_info->frame_height =
          static_cast<int>(applicationPlayer.frameHeight);
      const uint64_t abh2 = ABH_US();
      out_player_info->is_paused = applicationPlayer.paused;
      out_player_info->playback_rate = applicationPlayer.playbackRate;
      out_player_info->volume = applicationPlayer.volume;
      const uint64_t abh3 = ABH_US();
      out_player_info->dropped_video_frames =
          applicationPlayer.totalDroppedFrames;
      out_player_info->total_video_frames = applicationPlayer.totalFrames;

      NSTimeInterval currentDate = applicationPlayer.currentDate;
      if (currentDate > 0) {
        int64_t posixTime = currentDate * 1000000;
        int64_t startDate = PosixTimeToWindowsTime(posixTime);
        int64_t currentMediaTime = out_player_info->current_media_timestamp;
        if (currentMediaTime > 0) {
          startDate -= currentMediaTime;
        }
        out_player_info->start_date = startDate;
      } else {
        out_player_info->start_date = 0;
      }

      // Unfilled fields
      out_player_info->corrupted_video_frames = 0;
      const uint64_t abh4 = ABH_US();
      if (abh4 - abh0 > 3000) {
        SB_LOG(INFO) << "[ABHIJEET][SEEK] SbPlayerGetInfo SLOW total_us="
                     << (abh4 - abh0) << " currentTime_us=" << (abh1 - abh0)
                     << " duration+size_us=" << (abh2 - abh1)
                     << " paused+rate+volume_us=" << (abh3 - abh2)
                     << " frames+date_us=" << (abh4 - abh3)
                     << " mono_us=" << abh4
                     << " main=" << (NSThread.isMainThread ? 1 : 0)
                     << " tid=" << pthread_mach_thread_np(pthread_self());
      }
      return;
    }
  }
  // Normal player process
  player->GetInfo(out_player_info);
}

import sys
root = sys.argv[1]
def edit(path, pairs):
    s = open(path).read()
    for old, new in pairs:
        assert s.count(old) == 1, (path, old[:60], s.count(old))
        s = s.replace(old, new)
    open(path, 'w').write(s)

edit(root + '/application_player.mm', [(
'''                     << " since_issue_us=" << (ABH_US() - abhT0) << ABH_THR();
        if (!strongSelf) {
          return;
        }
''',
'''                     << " since_issue_us=" << (ABH_US() - abhT0) << ABH_THR();
        if (!strongSelf) {
          return;
        }
        // [ABHIJEET] PROBE: main-thread read in the seek completion.
        if (AbhProbeEnabled("main")) {
          [strongSelf abhProbeMainRead:"completion" force:true];
        }
''')])

edit(root + '/player_get_info.mm', [(
'''namespace {
''',
'''// [ABHIJEET] PROBE: implemented in application_player.mm.
@interface SBDApplicationPlayer (AbhProbe)
- (void)abhProbeGetInfo;
@end

namespace {
'''), (
'''      const uint64_t abh0 = ABH_US();
''',
'''      [applicationPlayer abhProbeGetInfo];  // [ABHIJEET] PROBE
      const uint64_t abh0 = ABH_US();
''')])

edit(root + '/url_player_get_extra_info.mm', [(
'''#include "starboard/common/log.h"
''',
'''#include "starboard/common/log.h"

#include <pthread.h>  // [ABHIJEET] PROBE
#include <time.h>     // [ABHIJEET] PROBE
'''), (
'''    NSRange bufferRange = applicationPlayer.bufferRange;
''',
'''    // [ABHIJEET] PROBE: time the loadedTimeRanges read.
    const uint64_t abh0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000;
    NSRange bufferRange = applicationPlayer.bufferRange;
    const uint64_t abh1 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000;
    static int abhCalls = 0;
    if (abh1 - abh0 > 1000 || (++abhCalls % 50) == 0) {
      SB_LOG(INFO) << "[ABHIJEET][SEEK] PROBE extrainfo bufferRange_us="
                   << (abh1 - abh0) << " start_us=" << bufferRange.location
                   << " len_us=" << bufferRange.length << " calls="
                   << abhCalls << " mono_us=" << abh1 << " main="
                   << (NSThread.isMainThread ? 1 : 0)
                   << " tid=" << pthread_mach_thread_np(pthread_self());
    }
''')])

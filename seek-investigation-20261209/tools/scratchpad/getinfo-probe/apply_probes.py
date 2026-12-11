import sys
p = sys.argv[1]
s = open(p).read()
def rep(old, new, count=1):
    global s
    assert s.count(old) == count, (old[:60], s.count(old))
    s = s.replace(old, new)

rep('#include "starboard/common/log.h"\n',
'''#include "starboard/common/log.h"
#include "starboard/common/time.h"  // [ABHIJEET] PROBE (include check)

// [ABHIJEET] PROBE: probes are enabled per run with SIMCTL_CHILD_ABH_PROBE,
// a comma separated list of: tb, obs, obsreads, main.
static bool AbhProbeEnabled(const char* name) {  // [ABHIJEET] PROBE
  const char* v = getenv("ABH_PROBE");
  return v && strstr(v, name);
}
''')

rep('''  bool _insufficientExternalProtection;
}
''', '''  bool _insufficientExternalProtection;

  // [ABHIJEET] PROBE: log-only periodic observer and main-thread read timer.
  id _abhObsToken;
  dispatch_queue_t _abhObsQueue;
  dispatch_source_t _abhMainTimer;
}
''')

rep('''  _playerView.player = _player;

  // The player may have become ready before its observer was added.
''', '''  _playerView.player = _player;

  // [ABHIJEET] PROBE: default actionAtItemEnd and enabled probes.
  SB_LOG(INFO) << "[ABHIJEET][SEEK] PROBE actionAtItemEnd="
               << (int)_player.actionAtItemEnd << " probes="
               << (getenv("ABH_PROBE") ? getenv("ABH_PROBE") : "none")
               << ABH_THR();
  // [ABHIJEET] PROBE: log-only periodic time observer on a private queue.
  if (AbhProbeEnabled("obs")) {
    _abhObsQueue =
        dispatch_queue_create("abhProbeObserverQueue", DISPATCH_QUEUE_SERIAL);
    __weak AVPlayer* abhWeakPlayer = _player;
    __weak SBDApplicationPlayer* abhWeakSelf = self;
    const bool abhReads = AbhProbeEnabled("obsreads");
    __block uint64_t abhLast = 0;
    _abhObsToken = [_player
        addPeriodicTimeObserverForInterval:CMTimeMake(200000, 1000000)
                                     queue:_abhObsQueue
                                usingBlock:^(CMTime time) {
          const uint64_t abhNow = ABH_US();
          AVPlayer* p = abhWeakPlayer;
          SBDApplicationPlayer* me = abhWeakSelf;
          const int tcs = p ? (int)p.timeControlStatus : -1;
          const float rate = p ? p.rate : -1;
          const uint64_t r0 = ABH_US();
          double ct = -2, cd = -2;
          uint64_t r1 = r0, r2 = r0;
          if (abhReads && p) {
            ct = CMTimeGetSeconds(p.currentTime);
            r1 = ABH_US();
            NSDate* d = p.currentItem.currentDate;
            cd = d ? d.timeIntervalSince1970 : 0;
            r2 = ABH_US();
          }
          SB_LOG(INFO) << "[ABHIJEET][SEEK] PROBE observer t="
                       << CMTimeGetSeconds(time) << " tcs=" << tcs
                       << " rate=" << rate << " ticket="
                       << (me ? me->_ticket : -1) << " since_prev_us="
                       << (abhLast ? abhNow - abhLast : 0)
                       << " status_rate_us=" << (r0 - abhNow)
                       << " ct=" << ct << " ct_us=" << (r1 - r0)
                       << " date=" << cd << " date_us=" << (r2 - r1)
                       << " sb_mono_us=" << starboard::CurrentMonotonicTime()
                       << ABH_THR();
          abhLast = abhNow;
        }];
  }
  // [ABHIJEET] PROBE: main-thread currentTime/currentDate reads every 100 ms.
  if (AbhProbeEnabled("main")) {
    __weak SBDApplicationPlayer* abhWeakSelf2 = self;
    __block int abhN = 0;
    _abhMainTimer =
        dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                               dispatch_get_main_queue());
    dispatch_source_set_timer(_abhMainTimer, DISPATCH_TIME_NOW,
                              100 * NSEC_PER_MSEC, 5 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(_abhMainTimer, ^{
      SBDApplicationPlayer* me = abhWeakSelf2;
      if (!me || !me->_player) {
        return;
      }
      [me abhProbeMainRead:"timer" force:(++abhN % 20) == 0];
    });
    dispatch_resume(_abhMainTimer);
  }

  // The player may have become ready before its observer was added.
''')

rep('''- (void)removePlayerNotifications {
''', '''- (void)removePlayerNotifications {
  // [ABHIJEET] PROBE: remove the log-only observer and timer.
  if (_abhObsToken) {
    [_player removeTimeObserver:_abhObsToken];
    _abhObsToken = nil;
  }
  if (_abhMainTimer) {
    dispatch_source_cancel(_abhMainTimer);
    _abhMainTimer = nil;
  }
''')

# main-thread read after seekToTime returns and in completion.
rep('''  SB_LOG(INFO) << "[ABHIJEET][SEEK] seekToTime returned target_us="
               << currentMediaTime << " took_us=" << (ABH_US() - abhT0)
               << ABH_THR();
}
''', '''  SB_LOG(INFO) << "[ABHIJEET][SEEK] seekToTime returned target_us="
               << currentMediaTime << " took_us=" << (ABH_US() - abhT0)
               << ABH_THR();
  // [ABHIJEET] PROBE: main-thread read right after the seek is issued.
  if (AbhProbeEnabled("main")) {
    [self abhProbeMainRead:"after_seek_issue" force:true];
  }
}

// [ABHIJEET] PROBE: timed currentTime/currentDate reads on main.
- (void)abhProbeMainRead:(const char*)where force:(bool)force {
  AVPlayer* p = _player;
  const uint64_t t0 = ABH_US();
  const double ct = CMTimeGetSeconds(p.currentTime);
  const uint64_t t1 = ABH_US();
  NSDate* d = p.currentItem.currentDate;
  const uint64_t t2 = ABH_US();
  if (force || t2 - t0 > 1000) {
    SB_LOG(INFO) << "[ABHIJEET][SEEK] PROBE main read where=" << where
                 << " ct=" << ct << " ct_us=" << (t1 - t0)
                 << " date=" << (d ? d.timeIntervalSince1970 : 0)
                 << " date_us=" << (t2 - t1) << " ticket=" << _ticket
                 << ABH_THR();
  }
}

// [ABHIJEET] PROBE: timebase vs currentTime, called from SbPlayerGetInfo().
- (void)abhProbeGetInfo {
  static const bool enabled = AbhProbeEnabled("tb");
  if (!enabled) {
    return;
  }
  AVPlayer* p = _player;
  if (!p) {
    return;
  }
  const uint64_t t0 = ABH_US();
  AVPlayerItem* item = p.currentItem;
  const uint64_t t1 = ABH_US();
  CMTimebaseRef tb = item.timebase;
  const uint64_t t2 = ABH_US();
  CMTime tbTime = kCMTimeInvalid;
  Float64 tbRate = -1;
  if (tb) {
    CMTimebaseGetTimeAndRate(tb, &tbTime, &tbRate);
  }
  const uint64_t t3 = ABH_US();
  const CMTime ct = p.currentTime;
  const uint64_t t4 = ABH_US();
  SB_LOG(INFO) << "[ABHIJEET][SEEK] PROBE getinfo tb_t="
               << (CMTIME_IS_NUMERIC(tbTime) ? CMTimeGetSeconds(tbTime) : -1.0)
               << " tb_rate=" << tbRate << " ct="
               << (CMTIME_IS_NUMERIC(ct) ? CMTimeGetSeconds(ct) : -1.0)
               << " item_us=" << (t1 - t0) << " timebase_us=" << (t2 - t1)
               << " tbget_us=" << (t3 - t2) << " ct_us=" << (t4 - t3)
               << " ticket=" << _ticket << ABH_THR();
}
''')
open(p, 'w').write(s)

import sys
p = sys.argv[1]
s = open(p).read()
def rep(old, new):
    global s
    assert s.count(old) == 1, (old[:70], s.count(old))
    s = s.replace(old, new)

# ivar for the poller.
rep('''  dispatch_source_t _abhMainTimer;
''', '''  dispatch_source_t _abhMainTimer;
  // [ABHIJEET] PROBE (verify): background poller of currentTime / timebase.
  dispatch_source_t _abhPollTimer;
''')

# Poller started with the other probes.
rep('''  // The player may have become ready before its observer was added.
''', '''  // [ABHIJEET] PROBE (verify): "ctpoll" reads currentTime and the timebase
  // every 10 ms on a private queue; "tbpoll" reads only the timebase every
  // 5 ms. Logs blocks over 2 ms and every timebase rate change.
  if (AbhProbeEnabled("ctpoll") || AbhProbeEnabled("tbpoll")) {
    const bool abhReadCt = AbhProbeEnabled("ctpoll");
    __weak AVPlayer* abhPollPlayer = _player;
    __block double abhLastRate = -2;
    __block uint64_t abhLastLog = 0;
    _abhPollTimer = dispatch_source_create(
        DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
        dispatch_queue_create("abhProbePollQueue", DISPATCH_QUEUE_SERIAL));
    const uint64_t abhPeriod = (abhReadCt ? 10 : 5) * NSEC_PER_MSEC;
    dispatch_source_set_timer(_abhPollTimer, DISPATCH_TIME_NOW, abhPeriod,
                              NSEC_PER_MSEC);
    dispatch_source_set_event_handler(_abhPollTimer, ^{
      AVPlayer* pp = abhPollPlayer;
      if (!pp) {
        return;
      }
      const uint64_t q0 = ABH_US();
      CMTimebaseRef tb = pp.currentItem.timebase;
      CMTime tbt = kCMTimeInvalid;
      Float64 tbr = -1;
      if (tb) {
        CMTimebaseGetTimeAndRate(tb, &tbt, &tbr);
      }
      const uint64_t q1 = ABH_US();
      double ct = -2;
      if (abhReadCt) {
        ct = CMTimeGetSeconds(pp.currentTime);
      }
      const uint64_t q2 = ABH_US();
      const bool rateChanged = tbr != abhLastRate;
      if (rateChanged || q2 - q1 > 2000 || q0 - abhLastLog > 1000000) {
        SB_LOG(INFO) << "[ABHIJEET][SEEK] PROBE poll tb_t="
                     << (CMTIME_IS_NUMERIC(tbt) ? CMTimeGetSeconds(tbt) : -1.0)
                     << " tb_rate=" << tbr << " prev_tb_rate=" << abhLastRate
                     << " tb_us=" << (q1 - q0) << " ct=" << ct
                     << " ct_us=" << (q2 - q1) << " start_us=" << q1
                     << ABH_THR();
        abhLastLog = q0;
      }
      abhLastRate = tbr;
    });
    dispatch_resume(_abhPollTimer);
  }

  // The player may have become ready before its observer was added.
''')

rep('''  if (_abhMainTimer) {
    dispatch_source_cancel(_abhMainTimer);
    _abhMainTimer = nil;
  }
''', '''  if (_abhMainTimer) {
    dispatch_source_cancel(_abhMainTimer);
    _abhMainTimer = nil;
  }
  if (_abhPollTimer) {  // [ABHIJEET] PROBE (verify)
    dispatch_source_cancel(_abhPollTimer);
    _abhPollTimer = nil;
  }
''')

# Timebase right after setting the rate, same thread.
rep('''  if (_player.rate == playbackRate) {
    return;
  }
  _player.rate = playbackRate;
}''', '''  if (_player.rate == playbackRate) {
    return;
  }
  _player.rate = playbackRate;
  // [ABHIJEET] PROBE (verify): timebase right after the rate setter returns,
  // on the same thread, before anything else can block.
  if (AbhProbeEnabled("ratelag")) {
    const uint64_t r0 = ABH_US();
    CMTimebaseRef tb = _player.currentItem.timebase;
    CMTime tbt = kCMTimeInvalid;
    Float64 tbr = -1;
    if (tb) {
      CMTimebaseGetTimeAndRate(tb, &tbt, &tbr);
    }
    const uint64_t r1 = ABH_US();
    SB_LOG(INFO) << "[ABHIJEET][SEEK] PROBE ratelag after_set rate="
                 << playbackRate << " tb_t="
                 << (CMTIME_IS_NUMERIC(tbt) ? CMTimeGetSeconds(tbt) : -1.0)
                 << " tb_rate=" << tbr << " read_us=" << (r1 - r0)
                 << ABH_THR();
  }
}''')

# Cancel the in-flight seek (item 6). Action probe, gated.
rep('''  // [ABHIJEET] PROBE: main-thread read right after the seek is issued.
  if (AbhProbeEnabled("main")) {''', '''  // [ABHIJEET] PROBE (verify): cancel the latest seek 30 ms after issue, with
  // no newer seek, to see which finished value and ticket the completion gets.
  if (AbhProbeEnabled("cancelseek") && currentMediaTime > 0) {
    __weak SBDApplicationPlayer* abhWeak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
                     SBDApplicationPlayer* me = abhWeak;
                     if (!me || !me->_player) {
                       return;
                     }
                     SB_LOG(INFO)
                         << "[ABHIJEET][SEEK] PROBE cancelPendingSeeks ticket="
                         << me->_ticket << ABH_THR();
                     [me->_player.currentItem cancelPendingSeeks];
                   });
  }
  // [ABHIJEET] PROBE: main-thread read right after the seek is issued.
  if (AbhProbeEnabled("main")) {''')

# first0 and split timebase timing in the GetInfo probe.
rep('''- (void)abhProbeGetInfo {
  AVPlayer* p = _player;
  if (!p) {
    return;
  }
''', '''- (void)abhProbeGetInfo {
  AVPlayer* p = _player;
  if (!p) {
    return;
  }
  // [ABHIJEET] PROBE (verify): the getters GetInfo keeps after the fix, timed
  // as the first AVFoundation reads of the call, then currentTime.
  static const bool first0 = AbhProbeEnabled("first0");
  if (first0) {
    const uint64_t g0 = ABH_US();
    const AVPlayerStatus ps = p.status;
    const uint64_t g1 = ABH_US();
    AVPlayerItem* gi = p.currentItem;
    const AVPlayerItemStatus is = gi.status;
    const uint64_t g2 = ABH_US();
    const CMTime gd = gi.duration;
    const uint64_t g3 = ABH_US();
    const AVPlayerTimeControlStatus gtcs = p.timeControlStatus;
    const uint64_t g4 = ABH_US();
    const float gr = p.rate;
    const uint64_t g5 = ABH_US();
    const float gv = p.volume;
    const uint64_t g6 = ABH_US();
    const CMTime gct = p.currentTime;
    const uint64_t g7 = ABH_US();
    SB_LOG(INFO) << "[ABHIJEET][SEEK] PROBE first0 status_us=" << (g1 - g0)
                 << " item_status_us=" << (g2 - g1)
                 << " duration_us=" << (g3 - g2) << " tcs_us=" << (g4 - g3)
                 << " rate_us=" << (g5 - g4) << " volume_us=" << (g6 - g5)
                 << " then_ct_us=" << (g7 - g6) << " status=" << (int)ps
                 << " item_status=" << (int)is << " dur="
                 << (CMTIME_IS_NUMERIC(gd) ? CMTimeGetSeconds(gd) : -1.0)
                 << " tcs=" << (int)gtcs << " rate=" << gr << " vol=" << gv
                 << " ct=" << (CMTIME_IS_NUMERIC(gct) ? CMTimeGetSeconds(gct) : -1.0)
                 << " ticket=" << _ticket << ABH_THR();
  }
''')

rep('''  CMTimebaseRef tb = item.timebase;
  const uint64_t t2 = ABH_US();
  CMTime tbTime = kCMTimeInvalid;
  Float64 tbRate = -1;
  if (tb) {
    CMTimebaseGetTimeAndRate(tb, &tbTime, &tbRate);
  }
  const uint64_t t3 = ABH_US();''', '''  CMTimebaseRef tb = item.timebase;
  const uint64_t t2 = ABH_US();
  // [ABHIJEET] PROBE (verify): CMTimebaseGetTime alone, then
  // CMTimebaseGetRate alone, before CMTimebaseGetTimeAndRate.
  CMTime tbOnly = tb ? CMTimebaseGetTime(tb) : kCMTimeInvalid;
  const uint64_t t2a = ABH_US();
  const Float64 tbRateOnly = tb ? CMTimebaseGetRate(tb) : -1;
  const uint64_t t2b = ABH_US();
  CMTime tbTime = kCMTimeInvalid;
  Float64 tbRate = -1;
  if (tb) {
    CMTimebaseGetTimeAndRate(tb, &tbTime, &tbRate);
  }
  const uint64_t t3 = ABH_US();
  SB_LOG(INFO) << "[ABHIJEET][SEEK] PROBE tbonly gettime_us=" << (t2a - t2)
               << " getrate_us=" << (t2b - t2a) << " t="
               << (CMTIME_IS_NUMERIC(tbOnly) ? CMTimeGetSeconds(tbOnly) : -1.0)
               << " rate=" << tbRateOnly << ABH_THR();''')
rep('''               << " tbget_us=" << (t3 - t2) << " ct_us=" << (t4 - t3)''',
    '''               << " tbget_us=" << (t3 - t2b) << " ct_us=" << (t4 - t3)''')
open(p, 'w').write(s)

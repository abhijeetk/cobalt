# Architecture proposal: non-blocking SbPlayerGetInfo in the tvOS URL player

- Status: Draft proposal. Not implemented. Not tested as a fix.
- Date: 2026-12-10
- Branch / base: `main_dec_9`, HEAD `ae64fb7e1b852`. All `file:line` references
  are to HEAD (`git show HEAD:<path>`). The working tree carries temporary
  tracing and probe logs, so its line numbers differ.
- Scope: `starboard/tvos/shared/media/application_player.mm` only. The URL
  player (AVPlayer + HLS) path of `SbPlayerGetInfo`. This is issue 4 in
  `REPORT.md`.
- Evidence base: log-only probes on the tvOS simulator (`runs/getinfo-*.log`)
  and the earlier tracing runs (`runs/sim-*.log`). There are no device runs of
  the probes or of the proposed change. The sketch diffs in `getinfo-fix/`
  were never built into a running binary as a fix.
- Revision: updated after `GETINFO-FIX-ARCHITECTURE-REVIEW.md`. Section 15
  lists each review point, whether it was rechecked, and what changed.
  Section 16 records the follow-up experiments in `GETINFO-FIX-VERIFICATION.md`
  (`runs/verify-*.log`) and what they changed.

SDK header paths are relative to
`$(xcrun --sdk appletvos --show-sdk-path)/System/Library/Frameworks/`
(AppleTVOS26.5.sdk on this machine). Log paths are relative to
`seek-investigation-20261209/`. `mono_us` values in logs are
CLOCK_UPTIME_RAW microseconds.

## 1. Summary

`SbPlayerGetInfo` on the URL player calls `AVPlayer.currentTime` and
`AVPlayerItem.currentDate` on the StarboardRenderer thread. On the simulator
these calls block. Both AVPlayer rate changes and seeks cause blocks: a pause
with no seek blocked 25 to 33 ms, a seek while already paused 23 to 35 ms, and
a seek while playing 47 to 67 ms (`GETINFO-FIX-VERIFICATION.md` item 2). In the
earlier session where AVPlayer was slow, 438 to 602 ms at startup, while a
seek is in flight, and right after playback restarts following a seek
(section 3.2). The Starboard contract says GetInfo is "expected to be
inexpensive and thread safe".

The visible cost (section 3.3): HAVE_ENOUGH at startup delayed by up to
602 ms, and tasks such as status callbacks and teardown queued behind a
block, including after a plain pause. The long currentTime freeze after a seek
(`REPORT.md` F) is not caused by the block: AVPlayer itself had not started
playing during it (section 3.3), so this fix is not expected to shorten it.

We propose two independent changes inside `SBDApplicationPlayer`:

1. Media time: report the seek target while a seek is pending, otherwise read
   `CMTimebaseGetTime(currentItem.timebase)`, clamped at 0. This is the same
   shape as the existing tvOS `AVSBSynchronizer::GetCurrentMediaTime`
   (`av_sample_buffer_synchronizer.mm:118-135`). Sketch:
   `getinfo-fix/step1-media-time.diff` (+46 / -5), plus the amendments in 6.1.
2. `currentDate`: we propose reporting `start_date = 0` (option B), unless a
   consumer turns up in `cobalt/internal/`. The cached date mapping (option A,
   `getinfo-fix/step2-current-date.diff`) stays a possible follow-up. This
   still needs an owner decision.

Before claiming GetInfo is non-blocking, the remaining AVFoundation getters
(`duration`, `status`, `timeControlStatus`, `rate`, `volume`) must be measured
as the first read in the call (section 12).

`player_get_info.mm`, `StarboardRenderer`, `SbPlayerBridge` and Mojo code would
not change.

## 2. Background: the call path

Each hop below was checked at HEAD.

Periodic media time (every 125 ms):

1. `MojoRendererService::SchedulePeriodicMediaTimeUpdates` starts a timer with
   `kTimeUpdateInterval = base::Milliseconds(125)`
   (`media/mojo/services/mojo_renderer_service.cc:28`, `:291-299`).
2. `MojoRendererService::UpdateMediaTime` calls `renderer_->GetMediaTime()`
   (`:271`) and sends `OnTimeUpdate(media_time, max_time, base::TimeTicks::Now())`
   (`:280`). When the Starboard bypass is active it returns early (`:264-268`),
   and `StarboardRendererWrapper::UpdateMediaTime` does the same poll instead
   (`media/mojo/services/starboard/starboard_renderer_wrapper.cc:43`, `:632-652`).
3. `StarboardRendererWrapper::GetMediaTime` forwards to the renderer
   (`starboard_renderer_wrapper.cc:348-351`).
4. `StarboardRenderer::GetMediaTime` calls `player_bridge_->GetInfo()`
   (`media/starboard/starboard_renderer.cc:548`). It returns `seek_time_`
   instead of the player time while `buffering_state_ == BUFFERING_HAVE_NOTHING`
   (`:591-593`).
5. `SbPlayerBridge::GetInfo` calls `sbplayer_interface_->GetInfo`
   (`media/starboard/sbplayer_bridge.cc:1109-1126`), which calls
   `SbPlayerGetInfo` (`media/starboard/sbplayer_interface.cc:124-129`).
6. `SbPlayerGetInfo` takes the URL branch
   (`starboard/tvos/shared/media/player_get_info.mm:46-52`) and reads
   `applicationPlayer.currentMediaTime` first, `currentDate` last (`:71`).
7. `-[SBDApplicationPlayer currentMediaTime]` reads `_player.currentTime`
   (`application_player.mm:585-595`, read at `:589`). `-currentDate` reads
   `_player.currentItem.currentDate` (`:659-661`).

On the URL player, `StarboardRenderer::GetMediaTime` also calls
`UpdateUrlPlayerVideoResolution` (`starboard_renderer.cc:555`, `:666-690`),
which calls `SbPlayerBridge::GetVideoResolution` and a second
`SbPlayerGetInfo` (`sbplayer_bridge.cc:612-633`, call at `:626`). So each tick
runs the URL branch of `SbPlayerGetInfo` twice. It also calls
`SbUrlPlayerGetExtraInfo` for the buffered range (`starboard_renderer.cc:567-577`,
`sbplayer_bridge.cc:600-601`).

Downstream: `MojoRenderer` interpolates between updates
(`media/mojo/clients/mojo_renderer.cc:163`, `:192-210`) and `PipelineImpl`
never lets time go backwards (`media/base/pipeline_impl.cc:1552-1556`). It
resets `last_media_time_` to 0 on seek (`:1386`).

Seek path: `SbPlayerBridge::Seek` increments `ticket_` and calls the
interface (`sbplayer_bridge.cc:524-525`), then `SbPlayerSeek` takes the URL
branch (`player_seek.mm:28-33`) and calls `-seekTo:ticket:`, which
`dispatch_async`es to the main queue (`application_player.mm:645-657`). The
block drops the seek if Initialized was not reported (`:649-653`), sets
`_ticket` (`:654`) and calls `-setCurrentMediaTime:` (`:624-643`), which drops
the seek if the player or item is not ready (`:625-630`), reports Prerolling
and calls `seekToTime:` with a completion that reports Presenting (`:631-642`).

## 3. Problem statement

### 3.1 Starboard contract

`starboard/player.h:595-597`:

> Gets a snapshot of the current player state and writes it to
> |out_player_info|. This function may be called very frequently from arbitrary
> threads and is expected to be inexpensive and thread safe.

The non-URL player meets this. `SbPlayerPrivateImpl::GetInfo` reads cached
values under `mutex_` and extrapolates while progressing
(`starboard/shared/starboard/player/player_internal.cc:117-137`, helper at
`:30-35`).

### 3.2 Measured evidence (simulator only)

How counted: the scripts are ad hoc `re`/`awk` passes over the named logs,
using the key=value fields of the quoted lines. Counts are mine. Where they
differ from `GETINFO-FIX-HANDOFF.md`, the handoff value is given in brackets.

Earlier session, production reads only (`runs/sim-single.log`,
`sim-double.log`, `sim-triple.log`, 42 lines matching
`SbPlayerGetInfo SLOW`, logged when a call exceeds 3 ms):

- `currentTime_us` around each seek: 16 to 37 ms (handoff: 27 to 38 ms; one
  16 ms sample is in `sim-double.log`).
- Long blocks, 438 to 599 ms, 20 in these three logs. Each one was placed
  against the last `seekToTime completion` before it ended:

  | Kind | Count | Where it ends |
  |---|---|---|
  | Startup: after the startup seek to 0 completes and rate 1 is set | 2 (599, 511 ms) | 512 to 600 ms after that completion |
  | Seek to 500 s in flight | 9 | at that seek's completion (0.0 to 0.1 ms) |
  | After the seek to 100 s completes and playback restarts | 9 | 540 to 678 ms after that completion |

  The often-quoted example `SLOW total_us=599628 currentTime_us=599610` in
  `sim-single.log` is a startup block, not a seek: it follows
  `completion finished=1 target_us=0 ... since_issue_us=199` and
  `setPlaybackRate 1 avplayer_rate=0`.
- `frames+date_us` when `currentDate` paid the block: 15 to 30.9 ms (handoff:
  15 to 48 ms; max sample 30,879 us).
- Control for tracing artifacts: `runs/sim-single-nomainct.log` and
  `sim-double-nomainct.log` read nothing on main, and still show
  `SLOW total_us` from 40,589 to 597,370 us. The blocks are not caused by the
  tracing.

This session (`runs/getinfo-*.log`, 19 logs):

- `PROBE getinfo` (probe at the start of `SbPlayerGetInfo`): `ct_us` (a
  `currentTime` read) max 70,467 us in `getinfo-tb-triple.log`; 47 of 3,030
  samples above 1 ms.
- `PROBE getinfo-first what=currentDate`: when `currentDate` is read first on
  the GetInfo thread it blocks up to 37,724 us without a date mapping
  (`getinfo-gidatefirst-single.log`) and 38,554 us with one
  (`getinfo-date-gidatefirst.log`).
- 87 `SbPlayerGetInfo SLOW` lines across the 19 logs, 84 with
  `currentTime_us` above 1 ms.
- AVPlayer seek latency (`seekToTime completion finished=1`, field
  `since_issue_us`): 109 completions, median 92.5 ms, max 160.2 ms. 19 of
  these are startup seeks to 0, most completing in microseconds (3 took 33.5
  to 39.0 ms); without them,
  90 seeks, median 113.5 ms, range 22.7 to 160.2 ms. The 400 to 600 ms regime
  did not occur in this session.

Teardown: in `runs/sim-probe-destroy.log`,
`SbPlayerGetInfo SLOW total_us=60521` ends at `mono_us=541363378172` and
`destroy mono_us=541363380831` follows 2.7 ms later on main.

Device: `REPORT.md` D18 cites a 40 ms gap on the StarboardRenderer thread in a
YouTube device log. That log is not in this folder, so I did not re-verify it.

`seekToTime:` itself returns in microseconds on main (for example
`seekToTime returned target_us=0 took_us=40` in `getinfo-obs-single.log`).

### 3.3 Effect

While the StarboardRenderer thread is blocked, everything posted to it waits:
player status tasks (`SbPlayerBridge::PlayerStatusCB` posts to `task_runner_`,
`sbplayer_bridge.cc:1418-1431`), buffering-state posts, Mojo calls and
teardown. Measured delay from `updatePlayerState state=2` (main) to the
posted `StarboardRenderer::OnBufferingStateChange ... state=1` task:

| Log | Startup (ticket 3) | After seeks |
|---|---|---|
| `sim-single.log` | 602 ms | 0 to 10 ms |
| `sim-triple.log` | 513 ms | 1 to 9 ms |
| `sim-double-nomainct.log` | 405 ms | 1 to 11 ms |
| `sim-single-v4.log` (fast session) | 1 ms | 0 to 4 ms |
| `getinfo-tb-single.log` (fast session) | 32 ms | 0 to 1 ms |

So the HAVE_ENOUGH delay is a startup effect. After a seek, HAVE_ENOUGH is not
delayed, because the in-flight block ends at the completion.

The block that starts after the seek to 100 s completes (table in 3.2) does
stop media-time updates: no `GetMediaTime` for 567 to 714 ms across each of
the 9 blocks. But right after each block, `GetMediaTime` still reads exactly
100.0 s and only starts advancing 253 to 259 ms later (for example
`sim-single.log`: `GetMediaTime sb=100 s ... mono_us=537518253955` through
`sb=100 s ... mono_us=537518384293`, then `sb=100.046 s`). AVPlayer had not
started playing during the block. So the freeze (frozenReadyMs 795 to 920 ms
in those runs) comes from AVPlayer's playback start, not from the block, and
this fix is not expected to shorten it. This agrees with the review's verdict
(`GETINFO-FIX-VERIFICATION.md` item 4). The timebase was not probed in that
session.

## 4. Goals and non-goals

Goals:

- `SbPlayerGetInfo` on the URL player does no AVFoundation call that was seen
  to block.
- While a seek is pending, GetInfo reports the seek target, like
  `SbPlayerPrivateImpl::Seek` (`player_internal.cc:70-78`).
- Outside seeks, reported media time stays within a few ms of
  `AVPlayer.currentTime`.
- No change outside `application_player.mm`.

Non-goals:

- `REPORT.md` issue 1 (Flush sends HAVE_NOTHING), issue 2 (its race), issue 3
  (superseded seek relabelled as Presenting; addressed by PR 14549), issue 5
  (rate and seek not ordered), issue 9 (stalls not reported as underflow).
- Device-specific behaviour. Nothing here was measured on a device.
- Caching the other getters (`duration`, `paused`, `rate`, `volume`, frame
  size), unless measurement shows they block. They were not seen to block:
  max `duration+size_us` 297 us and max `paused+rate+volume_us` 28 us over all
  212 SLOW lines in `runs/`. But they always ran after `currentTime` had
  already absorbed the block, and are logged only on SLOW calls. After this
  change `-duration` (`_player.status`, `currentItem.status`,
  `currentItem.duration`) becomes the first AVFoundation read in GetInfo.
  Measuring them as the first read is a prerequisite (section 12, run 0).

## 5. Current architecture

### 5.1 Threads

| Thread / queue | What runs there (HEAD) | Evidence |
|---|---|---|
| StarboardRenderer sequence (logs: `ThreadPoolSingleThreadSharedForeground0`, `main=0`) | `GetMediaTime`, `SbPlayerGetInfo` and every getter it calls, `SbPlayerSeek` / `-seekTo:ticket:` caller side, `SbPlayerSetPlaybackRate` | `starboard_renderer.cc:541`, `sbplayer_bridge.cc:1110`, `PROBE getinfo ... main=0` lines |
| Main queue (`CrBrowserMain`, `main=1`) | seek block, `_ticket` write, `-setCurrentMediaTime:`, `seekToTime:`, KVO hops, `destroy` | `application_player.mm:646-656`, `player_manager.mm:72-75` |
| AVPlayer seek completion | Not documented by the header. Observed on main in 107/107 (REPORT B8) | `AVPlayer.h:351` documents only the `finished=NO` rule |
| AVPlayerItem notifications | "may be posted on a different thread" | `AVPlayerItem.h:23` |

### 5.2 Shared state relevant here

| Field | Written | Read | Lock |
|---|---|---|---|
| `_ticket` | main, seek block (`application_player.mm:654`) | `updatePlayerState` under `@synchronized(self)` (`:719`) | write is unlocked |
| `_initializedReported` | main (`:449`) | main (`:444`, `:649`) | documented "Only accessed on the main thread" (`:212-215`) |
| `_player` | main (`:366`, `:800`) | any thread, including GetInfo | none (existing race, REPORT D17) |
| media time | not stored; read live from `AVPlayer.currentTime` | GetInfo thread | n/a |

### 5.3 Sequence at HEAD (one seek)

```
StarboardRenderer thread         main queue                   AVFoundation
------------------------         ----------                   ------------
SbPlayerBridge::Seek
 SbPlayerSeek -> seekTo:ticket:
   dispatch_async(main) ------>  _ticket = ticket
 (return)                        setCurrentMediaTime:
                                   Prerolling(_ticket)
                                   seekToTime: ------------->  seek runs
GetMediaTime
 SbPlayerGetInfo
  currentMediaTime
   AVPlayer.currentTime  ......  (blocks 16-70 ms on sim) ...
  currentDate (may block too)
                                 completion (seen on main) <-  done
                                   Presenting(_ticket) -> PostTask to
                                   StarboardRenderer thread
```

At HEAD the first GetInfo read after a seek also returns a stale value on the
simulator. In `getinfo-tb-single.log`, `getinfo-tb-double.log` and
`getinfo-tb-triple.log`, 21 of 87 in-flight samples had `ct` not at the
target, for example
`PROBE getinfo tb_t=501.307 tb_rate=1 ct=501.307 ... ct_us=38089` for a seek
to 100. Most of these are the blocked first read. In Chromium,
`StarboardRenderer::GetMediaTime` hides it while HAVE_NOTHING
(`starboard_renderer.cc:591-593`).

## 6. Proposed design

### 6.1 Step 1: media time

New ivars, documented as protected by `@synchronized(self)`
(`step1-media-time.diff`, first hunk): `NSInteger _seekTime`,
`int _seekTicket`, `bool _seekPending`.

Writers and readers:

| Line | Thread | Action |
|---|---|---|
| `-seekTo:ticket:` | caller (StarboardRenderer thread, or an nplb test thread) | under lock: `_seekTime = time; _seekTicket = ticket; _seekPending = true;` then dispatch to main as today |
| `-setCurrentMediaTime:` | main | captures `const int seekTicket = _ticket;` before `seekToTime:` |
| seek completion | where AVFoundation calls it (main observed) | under lock: if `_seekTicket == seekTicket`, `_seekPending = false`; then Presenting as today |
| `-currentMediaTime` | GetInfo caller | under lock: if pending, return `_seekTime`; else read the timebase without the lock |

The essential parts of the sketch, verbatim from `step1-media-time.diff`:

```objc
- (NSInteger)currentMediaTime {
  // Called from SbPlayerGetInfo() on the StarboardRenderer thread, which must
  // not block. AVPlayer.currentTime blocks for tens of ms after a seek or a
  // rate change. The item's timebase is read without blocking, but keeps the
  // pre-seek time until the seek completes, so report the seek target until
  // then, like SbPlayerPrivateImpl::Seek().
  @synchronized(self) {
    if (_seekPending) {
      return _seekTime;
    }
  }
  AVPlayerItem* item = _player.currentItem;
  CMTimebaseRef timebase = item.timebase;
  if (!timebase) {
    return 0;
  }
  CMTime time = CMTimebaseGetTime(timebase);
  if (!CMTIME_IS_NUMERIC(time)) {
    return -1;
  }
  return CMTimeConvertScale(time, 1000000, kCMTimeRoundingMethod_Default)
      .value;
}
```

```objc
        @synchronized(strongSelf) {
          if (strongSelf->_seekTicket == seekTicket) {
            strongSelf->_seekPending = false;
          }
        }
        [strongSelf updatePlayerState:kSbPlayerStatePresenting];
```

```objc
- (void)seekTo:(NSInteger)time ticket:(int)ticket {
  @synchronized(self) {
    _seekTime = time;
    _seekTicket = ticket;
    _seekPending = true;
  }
```

The diff applies cleanly to HEAD and the result is byte-identical to
`getinfo-fix/application_player.mm.step1` (checked with `patch` and `diff` on
a scratch copy).

Amendments to the sketch, not yet in `step1-media-time.diff`:

- Clamp at 0: `std::max(media_time, 0ll)`, as `AVSBSynchronizer` does. Fixes
  the -21.2 ms start sample (section 11).
- Use `kCMTimeRoundingMethod_QuickTime`, matching `AVSBSynchronizer`.
- Read `item.timebase` into a retained local (`CMTimebaseRef` is a CF type;
  `timebase` is a `nonatomic` property, `AVPlayerItem.h:396`). Low risk either
  way; the in-repo code does the same as the sketch.
- The dropped-seek clears from 6.2.
- Hold the target after completion until the timebase reaches it. Originally
  optional, to hide the post-seek dip. Now recommended: when the latest seek
  completes with `finished=NO` (forced with `cancelPendingSeeks`,
  `GETINFO-FIX-VERIFICATION.md` item 6), the timebase stayed at the old
  position (1.935 s, rate 0) for about 60 ms while `currentTime` and playback
  moved to the target (300 s). Without the hold, GetInfo would jump back to the
  old position for 60 to 190 ms. The hold covers this case and the dip. Still
  an owner decision; HEAD never calls `cancelPendingSeeks`.

Why the timebase (from the `PROBE getinfo` lines, 7 logs with the `tb`
probe, 3,030 samples):

- Cost: max `item_us` 136, `timebase_us` 133, `tbget_us` 155 (handoff: 136);
  max sum of the three 184 us. In the same calls `ct_us` reached 70,467 us.
  This probe called `CMTimebaseGetTimeAndRate`; `CMTimebaseGetTime` alone was
  measured later: max 187 us over 671 calls (`GETINFO-FIX-VERIFICATION.md`
  item 1).
- Accuracy: 2,078 samples with `tb_rate=1` outside a seek. 62 of them differ
  from `ct` by more than 2 ms, all within 300 ms after a seek completion (the
  post-seek dip, 6.0 to 22.6 ms below target; the last below-target sample
  is 49 to 110 ms after completion). Of the other 1,950, 2 differ by more than
  2 ms, both at playback start in `getinfo-tb-single.log`:
  `PROBE getinfo tb_t=-0.0211604 tb_rate=1 ct=0`. (Handoff: 1,826 samples,
  52 above 2 ms. I did not find which subset the handoff used.)
- Stall and end: after `playbackStalled` the timebase stays at
  `tb_t=39.8951 tb_rate=0 ct=39.8951` (660 samples,
  `getinfo-tbobs-stall.log`). After `playerItemDidReachEnd`:
  `tb_t=634.198 tb_rate=0 ct=634.198` (`getinfo-tbobs-end.log`). The default
  `actionAtItemEnd` was Pause (`PROBE actionAtItemEnd=1` in 19/19 logs;
  `AVPlayer.h:271`).

Why the seek override is still needed: the timebase keeps the old position
until the seek completes. In-flight samples with the timebase not at the
target: 12/14 (`getinfo-tb-single.log`), 27/29 (`tb-double`), 42/44
(`tb-triple`), counted with `probe/an_tb.py`. These match the handoff.

State transitions (one `SBDApplicationPlayer`):

| Event | `_seekPending` | `_seekTicket` | GetInfo returns |
|---|---|---|---|
| created | false | 0 | timebase, or 0 while no item / timebase |
| `seekTo(t, k)` | true | k | t |
| completion of seek k, `_seekTicket == k` | false | k | timebase |
| `seekTo(t2, k2)` while k pending | true | k2 | t2 |
| completion of k (superseded, `finished=NO` or late `finished=YES`) | unchanged (true) | k2 | t2 |
| completion of k2 | false | k2 | timebase |
| seek dropped (not initialized, or not ready) | see 6.2 | | |
| completion never runs (destroy in flight, REPORT D16) | stays true | | target; the player is being destroyed |

### 6.2 Dropped seeks: where to set and clear the pending flag

Both early returns drop a seek with no completion:
`!self->_initializedReported` in the seek block (`application_player.mm:649-653`)
and not-ready in `-setCurrentMediaTime:` (`:625-630`). With the sketch as
written, `_seekPending` stays true after such a drop, and GetInfo reports the
dropped target until a later seek completes.

The handoff (section 8) suggests setting the pending state inside the
main-queue block, after the `initialized` check. We do not recommend that:

- It makes the state asynchronous again. Between `SbPlayerSeek` returning and
  the block running on main, GetInfo would return the pre-seek timebase, which
  is the leak the override exists to remove. `SbPlayerPrivateImpl::Seek` sets
  the target synchronously (`player_internal.cc:72-77`), and a new nplb check
  "GetInfo right after SbPlayerSeek returns the target" would fail.
- With PR 14549 (section 10), `_seekTicket` written on main loses its purpose:
  if seek A completes and its main-queue block runs before seek B's block, A
  would clear the flag even though B was already issued.

We propose instead: keep the synchronous set in `-seekTo:ticket:`, and clear
the flag on both early returns, only if it still belongs to the dropped seek:

- In the seek block, before `return` at `:652`: under the lock, if
  `_seekTicket == ticket`, set `_seekPending = false`.
- In `-setCurrentMediaTime:`, before `return` at `:629`: the block set
  `_ticket = ticket` just before calling it (`:654-655`), so compare
  `_seekTicket == _ticket` under the lock.

This keeps "a dropped seek leaves no state behind", matches `url_player.h:75-76`
("An SbPlayerSeek() issued before Initialized is ignored"), and costs a few
lines. It is not in the sketch diffs yet.

Reachability: `REPORT.md` B10 and F show neither path is reachable from
Chromium (`StartPlayingFrom` runs only after Initialized,
`starboard_renderer.cc:1290-1298`; run `sim-probe-preinit.log`). nplb reaches
the first path: `SbUrlPlayerPrepareTest.SeekBeforeInitializedIsIgnored`
(`starboard/nplb/url_player_create_test.cc:398-416`). It seeks to 0 and never
reads GetInfo before the second seek, so it cannot tell the two variants apart.

### 6.3 Step 2: `start_date` (`currentDate`)

`AVPlayerItem.currentDate` blocks like `currentTime` (section 3.2), and the
timebase carries no date. Two options. Both need an owner decision because
they change what the Starboard API reports for streams with a date mapping.

Option A, cached mapping (`step2-current-date.diff`):

- A periodic time observer, 1 s interval, on a private serial queue created
  in `-initWithUrl:...`, added in `-assetTracksLoadedForAsset:` (main). The
  header requires a serial queue (`AVPlayer.h:444`) and retaining the token
  (`:447`). The block is "also invoked whenever time jumps and whenever
  playback starts or stops" (`AVPlayer.h:436`).
- The block (`-updateStartDate:`) reads `currentDate` and
  `currentItem.currentTime` on that queue and stores
  `_startDate = date - time` under the lock. It keeps a sample only if no seek
  was pending at the start and `_seekTicket` is unchanged at the end.
- `-currentDate` returns `_startDate + currentMediaTime / 1e6`, or 0. The
  existing math in `player_get_info.mm:71-82` then yields `start_date` as the
  Windows-epoch microseconds of `_startDate`.
- `-removePlayerNotifications` (main) calls `removeTimeObserver:`. An in-flight
  block may still finish (`AVPlayer.h:466-467`); it holds weak references.

Evidence for option A, simulator only:

- The observer ran on the private queue in every callback (`main=1` count 0
  over all `PROBE observer` lines in 10 logs).
- Reads inside the block can still block that queue: `ct_us` up to 72,119 us
  (`getinfo-obs-stall.log`), and with `datefirst` the first read (the date) up
  to 70,689 us (`getinfo-date-obsdatefirst.log`; in that mode `ct_us` times
  the date read, see the probe comment in `getinfo-probes-only.patch`).
- With the date proxy, `date - ct` equalled 1796860800 s
  (2026-12-10T00:00:00Z) within 0.5 ms in 133 of 134 full-precision samples
  (`getinfo-date-maindatefirst.log`, `getinfo-date-obsdatefirst.log`). One
  observer sample at seek issue was off by 401.4 s, which is why the sketch
  skips samples during seeks. (Handoff: within 0.3 ms. The other date logs
  print the date in `%g` format and cannot be used for this.)
- The callback at seek issue carries the stale pre-seek time with `tcs=0`, 0.3
  to 1.3 ms after `seekToTime returned` (`getinfo-obs-single.log`,
  `getinfo-tbobs-triple.log`). This is why the sketch reads the live
  `currentItem.currentTime` instead of the block's `time` argument.
- No observer callback after a finished completion was more than 10 ms below
  the seek target (tb and obs logs).

Option B, `start_date = 0`: return 0 from `-currentDate`. One line. It drops
the date for streams with `EXT-X-PROGRAM-DATE-TIME`.

Proposal: option B. It removes the last blocking read with one line, while
option A adds a private queue, an observer and blocking reads on that queue
for a field with no tvOS consumer. Option A also has two known defects in the
sketch: `-currentDate` calls `-currentMediaTime` a second time (the jitter in
section 11), and when media time is 0 or negative `player_get_info.mm:76-78`
does not subtract what `-currentDate` added. Keep option A as a follow-up if a
consumer appears.

Consumer analysis (`git grep` at HEAD over the whole tree):

- `SbPlayerInfo.start_date` is written only by `player_get_info.mm:79` and
  `:81`.
- It is read only by `SbPlayerBridge::GetStartDate`
  (`media/starboard/sbplayer_bridge.cc:635-647`, declared in
  `sbplayer_bridge.h:160`). `GetStartDate` has no callers.
- Blink does not expose it: `html_media_element.idl:66` has
  `// FIXME: Date getStartDate(); crbug.com/312699`.
- The non-URL `SbPlayerPrivateImpl::GetInfo` does not write `start_date`
  (`player_internal.cc:117-137`).
- Chromecast reads it: `chromecast/starboard/media/media/starboard_api_wrapper_14.cc:53`
  and `starboard_api_wrapper_15.cc:114` copy `sb_player_info.start_date`. That
  code is not part of a tvOS build, so it does not consume the tvOS value.
- Not searched: the untracked `cobalt/internal/` and `third_party/internal/`
  trees, and code outside this checkout.

Step 1 without step 2: GetInfo still reads the live `currentDate` at
`player_get_info.mm:71`, which then becomes the first blocking read in the
call. In `getinfo-gidatefirst-single.log` that read alone blocked up to 37.7 ms.
So step 1 alone does not make GetInfo non-blocking. Also, `start_date` would
then mix a live date with the seek target during a seek. No consumer exists,
but the value would be wrong in that window.

### 6.4 Mapping to SbPlayerPrivateImpl

| SbPlayerPrivateImpl (non-URL) | Proposed SBDApplicationPlayer |
|---|---|
| `Seek`: under `mutex_`, `media_time_ = seek_to_time`, `is_progressing_ = false`, `ticket_ = ticket` (`player_internal.cc:70-78`) | `-seekTo:ticket:`: under `@synchronized(self)`, `_seekTime`, `_seekTicket`, `_seekPending = true` |
| `UpdateMediaInfo` drops updates whose ticket is not `ticket_` (`:215-227`) | completion clears pending only if `_seekTicket == seekTicket` |
| `GetInfo` returns cached time, extrapolated with `CurrentMonotonicTime()` when progressing (`:117-137`, `:30-35`) | returns `_seekTime` when pending, else the item's timebase, which already advances with the clock |
| worker refreshes every 200 ms (`filter_based_player_worker_handler.cc:39`, `:429-449`) | no refresh needed for time; step 2 option A refreshes the date mapping every 1 s |

Closer precedent, on the same platform: `AVSBSynchronizer::GetCurrentMediaTime`
(`starboard/tvos/shared/media/av_sample_buffer_synchronizer.mm:118-135`), used
by the non-URL tvOS path. Under its mutex it returns `seek_to_time_` while
`seeking_`, otherwise
`CMTimeConvertScale(synchronizer_.currentTime, 1000000, kCMTimeRoundingMethod_QuickTime)`
clamped with `std::max(..., 0ll)`. Step 1 follows the same shape, with the
item's timebase in place of the synchronizer.

## 7. Layer decision

The change belongs in `SBDApplicationPlayer`:

- It owns the AVPlayer, the seek dispatch, the seek completion and teardown
  (`application_player.mm:344-387`, `:624-657`, `:684-689`, `:797-818`). Only
  it sees both the seek issue (caller thread) and the completion.
- It plays the role that `SbPlayerPrivateImpl` plays for the non-URL player,
  which is where that player keeps its media time. On tvOS the non-URL path
  already does the seek-target override in the platform layer
  (`AVSBSynchronizer`, 6.4).

Not `player_get_info.mm`: it is a stateless mapping from
`SBDApplicationPlayer` properties to `SbPlayerInfo` (`:37-91`). Putting state
there would still need hooks from `-seekTo:ticket:` and the completion.

Not `StarboardRenderer`: it is shared with non-URL playback and is a client of
the contract. Any GetInfo call blocks at HEAD, so the renderer could only
avoid the stall by moving Starboard calls to another thread. That would hide a
platform bug in Chromium code and risk changing non-URL behaviour.

## 8. Alternatives considered

| Alternative | Why not |
|---|---|
| Cache + 200 ms observer + extrapolation for media time (`getinfo-fix/rejected-v1-cache.diff`) | About twice the code. The stop callbacks at a stall and at end still report `tcs=2 rate=1` (`PROBE observer t=39.8946 tcs=2 rate=1` in `getinfo-obs-stall.log`; `t=634.198 tcs=2 rate=1` in `getinfo-obs-end.log`), so it would also need freezes in `playbackStalled:` and `playerItemDidReachEnd:`. |
| Timebase without the seek override | Reports the pre-seek position for most of the seek (81 of 87 in-flight samples, 6.1). |
| Observer on the main queue | `currentTime` on main right after `seekToTime:` blocked 33.7 to 72.9 ms (`where=after_seek_issue` in `getinfo-date-main.log`; up to 70.5 ms in `getinfo-main-single.log`), and `currentDate` first 35.6 to 68.8 ms (`getinfo-date-maindatefirst.log`). Main is the UI thread. |
| `dispatch_sync` to main from GetInfo, or a main-thread polling timer | Blocks main, and `dispatch_sync` from a thread that main may wait on risks deadlock. |
| Cache or move GetInfo off-thread in `StarboardRenderer` | Wrong layer (section 7). |
| Set the pending flag on main after the initialized check | Section 6.2. |

## 9. Threading and synchronization

Lock: `@synchronized(self)`, the file's existing lock (`application_player.mm:679`,
`:714`, `:735`, `:760`). It is recursive. A dedicated lock is possible but adds
a second pattern to the file; we see no need for it.

Existing holders of `@synchronized(self)` and what they call while holding it:

- `-disableCallbacks` (`:678-682`): writes a bool.
- `-updatePlayerState:` (`:714-721`) and `-updatePlayerError:message:`
  (`:735-751`): `SbPlayerBridge::PlayerStatusCB` / `PlayerErrorCB`, which only
  `PostTask` (`sbplayer_bridge.cc:1418-1431`, `:1440-1462`).
- `-processKeyRequest:` (`:760-778`): `EncryptedMediaInitDataEncounteredCB`,
  which only `PostTask`s (`sbplayer_bridge.cc:719-733`).

The new critical sections read or write ivars only and call nothing. So they
cannot be part of a lock cycle. The worst case for the GetInfo thread is a
short wait behind one of the callbacks above. In step 2, `-currentDate`
releases the lock before calling `-currentMediaTime`, and `-updateStartDate:`
does the blocking AVFoundation reads outside the lock.

Which thread runs each new line:

| New code | Thread |
|---|---|
| set pending in `-seekTo:ticket:` | caller of `SbPlayerSeek` (StarboardRenderer sequence in Chromium) |
| clear pending on dropped seek (6.2) | main |
| `seekTicket` capture | main |
| clear pending in completion | where AVFoundation runs it (main observed; main always after PR 14549) |
| `-currentMediaTime`, `-currentDate` | caller of `SbPlayerGetInfo` |
| observer add / remove (step 2 A) | main |
| `-updateStartDate:` (step 2 A) | private serial queue |

Ordering: the completion clears the flag before `updatePlayerState:Presenting`
posts the status. So by the time `StarboardRenderer::OnPlayerStatus` sets
HAVE_ENOUGH (`starboard_renderer.cc:1301-1306`) on its own sequence, GetInfo
already returns the timebase.

Off-main AVFoundation reads that remain: `_player`, `currentItem` and
`timebase` on the GetInfo thread. `rate` documents main-only access only
before tvOS 16 (`AVPlayer.h:151`); `currentItem`, `currentTime`, `currentDate`
and `timebase` are marked `NS_SWIFT_NONISOLATED` (`AVPlayer.h:255`, `:291`;
`AVPlayerItem.h:362`, `:396`). The tvOS deployment target is 18.4: tvOS builds
require `use_blink` (`build/config/apple/mobile_config.gni:128-129`), which
selects `"18.4"` (`build/config/ios/ios_sdk_overrides.gni:12-13`), used in the
`-target` triple (`build/config/ios/BUILD.gn:49-56`). `timebase` is declared
`nonatomic` (`AVPlayerItem.h:396`). The unlocked `_player` read while main sets
it to nil in `-shutdownPlayer` (`:800`) is an existing race (REPORT D17) that
this change does not widen.

## 10. Interaction with PR 14549

PR 14549, "tvos: Drop completions of superseded URL seeks" (open, branch
`next/tvos-url-player-drop-superseded-seeks`, base `main`). Its base blobs
match HEAD (`application_player.mm` `2d745e849c15`,
`url_player_create_test.cc` `fd6a948eb4af`). In `-setCurrentMediaTime:` it:

- adds `const int seekTicket = _ticket;` before `seekToTime:`;
- moves the completion body into `dispatch_async(dispatch_get_main_queue(), ...)`;
- returns early if `seekTicket != strongSelf->_ticket`, then reports
  Presenting. It does not look at `finished`.

It also adds nplb `SbUrlPlayerPrepareTest.BackToBackSeeksReportPresentingOnce`.
That test does not exist at HEAD.

Both PR 14549 and step 1 add the same `seekTicket` line in the same hunk
(`@@ -629`), so they conflict textually.

Proposed landing order: PR 14549 first, then step 1 rebased on it:

- Reuse the PR's `seekTicket`.
- Clear `_seekPending` inside the PR's main-queue block, after its ticket check
  and before `updatePlayerState:kSbPlayerStatePresenting`.
- Compare against `_seekTicket` (set on the caller thread), not `_ticket` (set
  on main). Case: seek A completes with `finished=YES` and its block reaches
  main before seek B's block. `_ticket` is still A, so the PR reports Presenting
  for A (the bridge drops it, since `ticket_` is already B). `_seekTicket` is B,
  so step 1 keeps the flag set and GetInfo keeps reporting B's target.

Combined effect: Presenting is reported only for the latest seek, and GetInfo
reports that seek's target until then. If step 1 lands first, PR 14549 rebases
onto the capture and the clear; the hunks conflict but the logic does not.

## 11. Risks and edge cases

- Latest seek finishing with `finished=NO` and no newer seek. Triggered on
  the simulator with a temporary `cancelPendingSeeks` probe: all 6
  completions arrived with `finished=NO` and the latest ticket, the timebase
  kept the old position for about 60 ms, and playback continued from the
  target. Clearing pending only on `finished=YES` would freeze GetInfo at the
  target while playback moves on; accepting the timebase gives a backward
  jump. The hold-until-reached amendment (6.1) handles it. A network failure
  mid-seek gave no completion at all within 7 s, so it does not trigger this.
  Interacts with PR 14549, which also ignores `finished`.
- Timebase lag after a rate change without a seek: small. A 5 ms
  timebase-only poller saw rate 0 after 1.6 to 7.3 ms and rate 1 after 10 to
  18 ms. A rate 1 set during a seek takes effect at the seek completion, 90
  to 98 ms later. The review's 31 to 72 ms came from GetInfo calls that were
  already blocked. Test plan run 12 passes on the simulator: no forward
  overshoot after a pause, settled within one 125 ms tick
  (`GETINFO-FIX-VERIFICATION.md` item 3).
- Post-seek dip. After completion the timebase was 6.0 to 22.6 ms below the
  target for up to 110 ms (6.1). StarboardRenderer forwards it once Presenting
  arrives. Whether the page then sees a value below the target depends on
  `MojoRenderer` interpolation and `PipelineImpl` clamping; not run. Expect
  possible `CLAMPED` lines of about 25 ms after a seek.
- Negative time at playback start. The timebase read -21.2 ms while
  `currentTime` read 0 (two samples in `getinfo-tb-single.log`). The sketch
  would report a negative `current_media_timestamp`. `PipelineImpl` would clamp
  it to the 0 it resets to on seek (`pipeline_impl.cc:1386`, `:1552`), but the
  Starboard value would still be negative. We propose clamping to 0 in
  `-currentMediaTime`; this is not in the sketch.
- Timebase cost is measured, not documented. `CMSync.h:549-555` says only
  "Retrieves the current time from a timebase". Measured max 187 us for
  `CMTimebaseGetTime` alone (fast regime only).
- Dropped seeks. Handled by 6.2 if adopted; otherwise the dropped target sticks
  until the next completed seek.
- Destroy during a seek. The completion may never run (REPORT D16). The flag
  stays set, but the player is going away.
- Precision. Integer microseconds via `CMTimeConvertScale`, which replaces the
  `float` conversion at `application_player.mm:593` (REPORT issue 11). For
  option A, a double of seconds near 1.8e9 has a resolution of 2^-22 s, about
  0.24 us.
- `start_date` jitter (option A). GetInfo reads `currentMediaTime` twice (once
  directly, once inside `-currentDate`). If they differ, `start_date` moves by
  the difference (microseconds). Not measured.
- Live streams and date changes (option A). Only a VOD stream with one injected,
  constant `EXT-X-PROGRAM-DATE-TIME` was tested. The mapping is refreshed every
  second and on time jumps, but no run covers a changing mapping.
- Observer cost (option A). With the observer on, the `SbPlayerGetInfo SLOW`
  counts (1 to 7 per log) and frozenReadyMs (202 to 274 ms) stayed in the same
  range as without it. That is a coarse comparison across separate runs.
- FairPlay. The simulator cannot play FairPlay, so timebase and observer
  behaviour with encrypted streams is untested.

## 12. Test and verification plan

None of this has been run for the fix. Build:
`ninja -C out/tvos-arm64-simulator_qa cobalt -j14` (simulator) and the user's
documented device command `ninja -C out/tvos-arm64-device_qa cobalt nplb media_unittests -j50`.
Keep the `[ABHIJEET][SEEK]` tracing, drop the probes
(`patch -R -p1 < seek-investigation-20261209/getinfo-fix/getinfo-probes-only.patch`).
The `SbPlayerGetInfo SLOW` tracing would need to time `currentMediaTime`
instead of `currentTime`; its field names would then change meaning.

| # | Run | Pass criteria |
|---|---|---|
| 0 | Prerequisite, with the probes: read `duration`, `status`, `timeControlStatus`, `rate`, `volume` first in GetInfo, before any `currentTime`, over single/double/triple and startup | Each under 1 ms. If any blocks, cache it in step 1 before going further. |
| 1 | Step 1 (+6.2). `run_sim.sh <name> "case=single&runs=3"`, then `double`, `triple` | Page PASS 3 each. No SLOW line whose media-time part is over 1 ms. Primary metric: startup delay from `updatePlayerState state=2 ticket=3` to the posted HAVE_ENOUGH task under 10 ms (baseline up to 602 ms). frozenReadyMs within the session baseline (202 to 274 ms). Any `CLAMPED` line within 25 ms of the seek target. |
| 2 | Step 1 + step 2 (A or B), same three runs | As 1, and zero `SbPlayerGetInfo SLOW` lines. |
| 3 | Stall: `stall_proxy2.py 4 60`, `start=1&watch=80` | `GetMediaTime` time stops at the `playbackStalled` position (39.89 s in the probe runs). |
| 4 | End: `start=625&watch=20` | `GetMediaTime` time stops at 634.198 s. |
| 5 | Destroy: `probe.html?case=destroy` | No SLOW line before `destroy`; no exception from `removeTimeObserver:` (option A). |
| 6 | Date, option A: `probe/date_proxy.py`, `case=single&runs=3` | `start_date` equals 2026-12-10T00:00:00Z in Windows-epoch microseconds within 1 ms and is constant across seeks. Option B: `start_date == 0`. |
| 7 | nplb `SbUrlPlayerPrepareTest.*` at HEAD, including `SeekBeforeInitializedIsIgnored` | All pass. |
| 8 | nplb `BackToBackSeeksReportPresentingOnce` (after PR 14549 lands) | Passes with step 1 on top. |
| 9 | New nplb test: after Initialized, `SbPlayerSeek(player_, 1'250'000, ...)`, then `SbPlayerGetInfo` immediately and after Presenting | Exactly 1,250,000 before Presenting; within 25 ms of it after. Non-zero target so it differs from the start position. |
| 10 | New nplb test (if 6.2 adopted): `SbPlayerSeek` to a non-zero target before Initialized, then `SbPlayerGetInfo` after Initialized | Does not report the dropped target. |
| 11 | Slow regime: a run where AVPlayer seeks take hundreds of ms (the earlier session) with the timebase probe | Timebase reads stay under 1 ms while `currentTime` blocks for hundreds of ms. Not yet observed in any session. |
| 12 | Pause and play without a seek (page `pause()` then `play()`) | GetInfo stops within one 125 ms tick of the pause, with no forward overshoot beyond 50 ms. |
| 13 | Superseded seek and pre-init dropped seek, both with non-zero targets (nplb) | GetInfo reports the latest target, never a dropped or superseded one. |
| 14 | Device: runs 0 to 6 and 11 to 13, plus a FairPlay stream | Same criteria. GetMediaTime never reports the pre-seek position during a seek. Timebase reads stay under 1 ms. |

nplb fixture: `test/starboard/nplb/url_player/bear-1280x720.mp4`, 2.76 s
(`url_player_create_test.cc:159`, `:163`). It has no date mapping, so it does
not exercise step 2 option A.

## 13. Open questions and unverified items

- Device behaviour of everything above: timebase cost, timebase position
  during and after seeks, observer behaviour, size of the blocks. No device run
  exists. Note: the handoff says `out/tvos-arm64-device_qa/args.gn` is empty.
  Today it has content (602 bytes, modified Dec 9 22:16) and a `cobalt.app`
  exists in that directory (Dec 10 00:01). I did not build or run it.
- The 400 to 600 ms regime. AVPlayer seeks were fast in this session, so the
  timebase was only measured while `currentTime` blocked up to 70 ms.
- Cause of the blocks: settled, both (item 2 of the verification). Not open.
- Remaining getters read first: settled in the fast regime, none over 1 ms
  (verification item 0). Open only for the slow regime and device.
- The slow regime could not be reproduced: 0.6 s per-segment network delay
  made seeks take 1.3 to 1.5 s, yet GetInfo blocks peaked at 27 ms. So a long
  seek does not by itself cause the long blocks; their trigger is unknown.
- `NS_SWIFT_NONISOLATED` on `currentItem`, `timebase` (`AVPlayer.h:255`,
  `AVPlayerItem.h:396`) marks thread safety, not "never blocks": `currentTime`
  has the same marker (`AVPlayer.h:291`) and blocks.
- Whether `CMTimebaseGetTime` can block. Undocumented; measured max 187 us
  alone and 200 us with item + timebase, fast regime only (verification
  item 1). Unmeasured in the slow regime and on device.
- Why the getters block. Inside AVFoundation. Without a date mapping, the
  `currentTime` read after a blocked `currentDate` was fast (max 65 us,
  `getinfo-gidatefirst-single.log`). With a mapping, 2 of 7 blocked calls
  blocked in both reads (`first_us=38554 then_ct_us=32093` and
  `first_us=27915 then_ct_us=15462`, `getinfo-date-gidatefirst.log`). So
  "whichever runs first pays" is not always true.
- Owner decision on `start_date`: option A or option B.
- Consumers of `start_date` in `cobalt/internal/`, `third_party/internal/` or
  outside this checkout. Not searched.
- The 40 ms device gap in REPORT D18. The YouTube log is not in this folder.
- Behaviour of `AVPlayer.currentTime` near the post-seek dip on device, and
  whether a page-visible backward step can occur (section 11).

## 14. References

Code (HEAD `ae64fb7e1b852`):

- `starboard/tvos/shared/media/application_player.mm`: `:99-221` ivars,
  `:344-387`, `:585-595`, `:624-657`, `:659-661`, `:678-689`, `:702-727`,
  `:797-818`
- `starboard/tvos/shared/media/player_get_info.mm:37-91`
- `starboard/tvos/shared/media/player_seek.mm:22-38`
- `starboard/tvos/shared/media/player_manager.mm:64-76`
- `starboard/tvos/shared/media/url_player.h:70-76`
- `starboard/player.h:181-191`, `:595-603`
- `starboard/shared/starboard/player/player_internal.cc:30-35`, `:70-81`,
  `:117-137`, `:215-227`
- `starboard/shared/starboard/player/filter/filter_based_player_worker_handler.cc:39`, `:429-449`
- `starboard/nplb/url_player_create_test.cc:159-169`, `:180`, `:355-416`
- `media/starboard/starboard_renderer.cc:540-598`, `:666-690`, `:1289-1310`
- `media/starboard/sbplayer_bridge.cc:488-526`, `:612-647`, `:719-733`,
  `:1109-1135`, `:1226-1234`, `:1418-1462`
- `media/starboard/sbplayer_interface.cc:124-129`
- `media/mojo/services/mojo_renderer_service.cc:28`, `:257-299`
- `media/mojo/services/starboard/starboard_renderer_wrapper.cc:43`,
  `:348-351`, `:632-676`
- `media/mojo/clients/mojo_renderer.cc:158-165`, `:192-210`
- `media/base/pipeline_impl.cc:1386`, `:1538-1560`
- `third_party/blink/renderer/core/html/media/html_media_element.idl:66`
- `build/config/apple/mobile_config.gni:128-129`,
  `build/config/ios/ios_sdk_overrides.gni:10-16`, `build/config/ios/BUILD.gn:46-56`

SDK headers (AppleTVOS26.5.sdk):

- `AVFoundation.framework/Headers/AVPlayer.h`: `:48-49` (KVO queue), `:151`
  (rate off main since tvOS 16), `:255` (`currentItem`), `:271`
  (`AVPlayerActionAtItemEndPause`), `:291` (`currentTime`), `:351` (prior seek
  `finished=NO`), `:433-436` (observer timing), `:444`, `:447`, `:466-467`
  (observer queue, token, removal)
- `AVFoundation.framework/Headers/AVPlayerItem.h`: `:23` (notification
  thread), `:359-362` (`currentDate`), `:392-396` (`timebase`), `:493`
  (`loadedTimeRanges`)
- `CoreMedia.framework/Headers/CMSync.h:549-555` (`CMTimebaseGetTime`)
- `CoreMedia.framework/Headers/CMTime.h:150` (`CMTIME_IS_NUMERIC`),
  `:274` (`kCMTimeRoundingMethod_Default`), `:278-290` (`CMTimeConvertScale`)

Investigation files (`seek-investigation-20261209/`):

- `GETINFO-FIX-HANDOFF.md`, `REPORT.md` (issues 1 to 11, sections B, D, F)
- `getinfo-fix/step1-media-time.diff`, `getinfo-fix/step2-current-date.diff`,
  `getinfo-fix/application_player.mm.step1`,
  `getinfo-fix/application_player.mm.step1+2`,
  `getinfo-fix/rejected-v1-cache.diff`, `getinfo-fix/getinfo-probes-only.patch`
- `probe/an_tb.py`, `probe/an_obs.py`, `probe/date_proxy.py`,
  `probe/stall_proxy2.py`, `probe/probe.html`, `run_sim.sh`
- Logs: `runs/getinfo-tb-{single,double,triple}.log`,
  `runs/getinfo-tbobs-{triple,stall,end}.log`, `runs/getinfo-obs-{single,stall,end,destroy}.log`,
  `runs/getinfo-obsreads-single.log`, `runs/getinfo-main-single.log`,
  `runs/getinfo-xrfirst-single.log`, `runs/getinfo-gidatefirst-single.log`,
  `runs/getinfo-date-{main,maindatefirst,gidatefirst,obsdatefirst,tbobs}.log`,
  `runs/sim-{single,double,triple}.log`, `runs/sim-probe-destroy.log`,
  `runs/sim-probe-preinit.log`

PR: youtube/cobalt#14549 (read only, `gh pr diff 14549 -R youtube/cobalt`).

## 15. Review response

Source: `GETINFO-FIX-ARCHITECTURE-REVIEW.md`. "Rechecked" means checked again
for this revision against code at HEAD or the logs.

| Review point | Rechecked | Result | Change in this document |
|---|---|---|---|
| 3: the 599 ms example is a startup block | Yes (`sim-single.log`) | Agree | 3.2 relabelled; long blocks split into startup / in-flight / after-restart |
| 4: short blocks may come from the rate change, not the seek | Timing yes | Agree, cause unresolved | Summary and 13 |
| 5: `nomainct` logs rule out tracing artifacts | Yes | Agree | 3.2 |
| 6: `AVSBSynchronizer` precedent, QuickTime rounding, clamp at 0 | Yes (`av_sample_buffer_synchronizer.mm:118-135`) | Agree | 1, 6.1 amendments, 6.4, 7 |
| 7: `-duration` becomes the first read; other getters unmeasured | Code yes | Agree | 1, 4, 12 run 0 |
| 8: `start_date` has a reader in the tree | Yes (chromecast) | Agree; not a tvOS consumer | 6.3 |
| 9: startup HAVE_ENOUGH delay 405 to 602 ms, after seeks within 11 ms | Yes (table in 3.3) | Agree | 3.3, 12 run 1 metric |
| 10: in the slow regime the block ends at the seek completion | Yes, for seeks to 500 s (9 of 9) | Agree, but incomplete: 9 more long blocks start after the seek to 100 s completes | 3.2 table |
| Verdict: the fix will not shorten the post-seek freeze much | Yes, by log analysis (verification item 4) | Agree. An earlier revision disagreed; that was wrong, AVPlayer had not started playing during the block | 1, 3.3 |
| 12: `NS_SWIFT_NONISOLATED` is not "never blocks" | Headers cited | Agree | 13 |
| 13: timebase never measured during a long block | Matches 13 | Agree | 12 run 11 |
| 14, 16: post-seek dip, negative start time | Already in the document | Agree | 6.1 amendments (clamp, optional hold) |
| 15: timebase lags rate 0 by 31 to 72 ms | Yes (verification item 3) | Disagree: real lag 1.6 to 18 ms; the review's samples came from blocked calls | 11 |
| 17: latest seek with `finished=NO` and no newer seek | Header only | Agree as an edge case | 11 |
| 18: no lock cycles | Matches 9 | Agree | none |
| 19: small number errors | Yes (30,879 us; startup seeks 33.5 to 39.0 ms) | Agree | 3.2 |
| Step 2 defects and option B preference | `player_get_info.mm:71-82` read | Agree | 6.3 proposal changed to option B |
| Hold until the timebase reaches the target | Yes (verification item 6) | Agree: needed for the `finished=NO` case | 6.1 amendments |

## 16. Verification results

Source: `GETINFO-FIX-VERIFICATION.md`, logs `runs/verify-*.log`, simulator
only, fast regime (seek median 103 ms).

| Item | Verdict | Change here |
|---|---|---|
| 0: other getters read first | VERIFIED: none over 1 ms in 1,001 calls (max 810 us, `duration`); `currentTime` after them still blocked up to 46.7 ms | No cache needed for them; run 0 in section 12 met on the simulator |
| 1: `CMTimebaseGetTime` cost | VERIFIED: max 187 us over 671 calls, p99 24 us; item + timebase + time max 200 us | Caveat in 6.1 resolved |
| 2: cause of blocks | Both rate changes and seeks; a pause with no seek blocks 25 to 33 ms | Sections 1 and 13 |
| 3: timebase lag after rate change | Review's 31 to 72 ms WRONG; real lag 1.6 to 18 ms | Section 11 |
| 4: after-restart block causes the freeze | WRONG (my claim): AVPlayer had not started playing; the review was right | Sections 1 and 3.3; section 15 row corrected |
| 5: slow regime with timebase | UNVERIFIED: not reproduced; long seeks alone do not cause long blocks | Section 13 |
| 6: latest seek `finished=NO` | Triggered with `cancelPendingSeeks`; backward jump without a hold | Hold-until-reached now recommended (6.1) |
| 7: negative start time | Seen again, -7.5 to -15.8 ms in 4 logs | Clamp at 0 stays |

# Proposal: make SbPlayerGetInfo non-blocking in the tvOS URL player

> Synced on 2026-12-10 with `GETINFO-FIX-ARCHITECTURE.md` (after its review, `GETINFO-FIX-ARCHITECTURE-REVIEW.md`, and the follow-up experiments, `GETINFO-FIX-VERIFICATION.md`). The architecture document is the primary design reference. Sections 6 and 7 below are the original experiment record; where they differ from section 0, section 0 is current.

## 0. Current conclusion

- **The bug.** `SbPlayerGetInfo` on the URL player reads `AVPlayer.currentTime`
  and `currentItem.currentDate` on the StarboardRenderer thread, and both
  block. Rate changes and seeks both cause blocks: a pause with no seek
  25-33 ms, a seek while paused 23-35 ms, a seek while playing 47-67 ms
  (`GETINFO-FIX-VERIFICATION.md` item 2). One earlier session also showed
  438-602 ms blocks at startup, during seeks and after playback restarts; that
  regime did not reproduce.
- **What a fix would improve.** The startup HAVE_ENOUGH delay (405-602 ms in
  the slow runs, `GETINFO-FIX-ARCHITECTURE.md` 3.3) and anything queued behind a
  block (status callbacks, teardown), including after a plain pause.
- **What it would not improve.** The currentTime freeze after a seek. During
  the long after-restart blocks AVPlayer had not started playing yet: right
  after each block `GetMediaTime` still read the target for 253-259 ms
  (verification item 4).
- **Proposed design**, in `application_player.mm` only, the same shape as
  `AVSBSynchronizer::GetCurrentMediaTime`
  (`av_sample_buffer_synchronizer.mm:118-135`):
  1. Media time: report the seek target while a seek is pending, otherwise
     `CMTimebaseGetTime(currentItem.timebase)` (max 187 us over 671 calls,
     verification item 1). Amendments to `getinfo-fix/step1-media-time.diff`:
     - clamp at 0 (the timebase read -7.5 to -21.2 ms at playback start);
     - `kCMTimeRoundingMethod_QuickTime`;
     - clear the pending flag on both dropped-seek early returns, only if
       `_seekTicket` still matches;
     - keep reporting the target until the timebase reaches it, which covers
       a latest seek ending with `finished=NO` (forced with
       `cancelPendingSeeks`; the timebase kept the old position about 60 ms,
       verification item 6) and the post-seek dip. This one is an owner
       decision.
  2. `start_date`: report 0 (option B). No tvOS consumer was found; the only
     reader in the tree is Chromecast code, not part of a tvOS build. The
     observer cache (option A, section 5 step 2 below) is a follow-up if a
     consumer appears. Owner decision.
  3. The other getters (`duration`, `status`, `timeControlStatus`, `rate`,
     `volume`) need no change: none over 1 ms as the first read in 1,001
     calls (verification item 0).
  4. Land PR 14549 first; both edit the same completion handler (section 9).
- **Still open.** Device runs, the slow regime, FairPlay, live streams with a
  changing date mapping, and `start_date` readers in the untracked internal
  trees.

Status: proposal. Nothing in this document is implemented in the repo. The
working tree only has temporary tracing and probe logs (listed in section 12).

Line numbers refer to the unmodified HEAD of branch `main_dec_9` (read them with
`git show HEAD:<path>`). SDK header paths are relative to
`$(xcrun --sdk appletvos --show-sdk-path)/System/Library/Frameworks/` (tvOS 26.5
SDK). Logs live in `runs/` next to this file. "mono_us" values in the logs are
CLOCK_UPTIME_RAW microseconds.

## 1. Problem and evidence

On the URL player (AVPlayer + HLS), `SbPlayerGetInfo` runs on the
StarboardRenderer thread and calls two AVFoundation getters that block:

- `AVPlayer.currentTime`, via `-[SBDApplicationPlayer currentMediaTime]`
  (`starboard/tvos/shared/media/player_get_info.mm:51-52`,
  `application_player.mm:585-595`).
- `AVPlayerItem.currentDate`, via `-[SBDApplicationPlayer currentDate]`
  (`player_get_info.mm:71`, `application_player.mm:659-661`).

While the thread is blocked, player status callbacks, buffering posts, mojo
time updates and teardown all wait behind it. See `REPORT.md` section 1
(issue 4), A7, D17, D18, E19, section 3 (item 4) and section F.

Measured on the simulator:

- Earlier session (`runs/sim-single.log`, `sim-double.log`, `sim-triple.log`):
  `currentTime` blocked 16-37 ms after every seek and 438-599 ms when AVPlayer
  seeks were slow. `currentDate` blocked 15-30 ms on the GetInfo thread.
- Teardown waited 60 ms behind a blocked GetInfo (`runs/sim-probe-destroy.log`).
- This session (section 6): `currentTime` blocked up to 70.5 ms on the
  StarboardRenderer thread, and `currentDate`, when read first, blocked up to
  38.6 ms. AVPlayer seeks were fast in this session (90 non-startup seeks,
  median 113.5 ms, range 22.7-160.2 ms), so the 400-600 ms regime did not occur.
- Device: the YouTube log in `REPORT.md` D18 shows a 40 ms gap on the
  StarboardRenderer thread after a seek.

`seekToTime:` itself returns in microseconds on main. The block is inside the
getters.

## 2. The Starboard contract

`starboard/player.h:595-597`:

> Gets a snapshot of the current player state and writes it to
> |out_player_info|. This function may be called very frequently from
> arbitrary threads and is expected to be inexpensive and thread safe.

The URL player breaks this. The non-URL player keeps it:
`SbPlayerPrivateImpl::GetInfo` reads cached values under a mutex and
extrapolates media time (`starboard/shared/starboard/player/player_internal.cc:117-137`,
`:30-35`). `Seek` stores the target synchronously (`:70-78`) and
`UpdateMediaInfo` drops updates with a stale ticket (`:215-227`). The worker
refreshes the cache every 200 ms
(`starboard/shared/starboard/player/filter/filter_based_player_worker_handler.cc:39`,
`:429-449`).

## 3. Field table

"Blocks" is measured in this session's runs (section 6) unless noted.

| SbPlayerInfo field | Getter (application_player.mm) | AVFoundation API | Blocks? | Consumer | Freshness needed |
|---|---|---|---|---|---|
| current_media_timestamp | `currentMediaTime` :585-595 | `AVPlayer.currentTime` (AVPlayer.h:286-291) | Yes, up to 70.5 ms | `SbPlayerBridge::GetInfo` (sbplayer_bridge.cc:1109-1133), then `StarboardRenderer::GetMediaTime` (starboard_renderer.cc:540-598), which replaces it with `seek_time_` while HAVE_NOTHING (:591-593). Polled every 125 ms by `MojoRendererService::UpdateMediaTime` (mojo_renderer_service.cc:28, :257-281) or the bypass path (starboard_renderer_wrapper.cc:43, :638-650). MojoRenderer interpolates (mojo_renderer.cc:163, :192-210). PipelineImpl never lets time go backwards (pipeline_impl.cc:1552). | Must match the time of the call, because the consumer stamps it with `TimeTicks::Now()` (mojo_renderer_service.cc:280). |
| start_date | `currentDate` :659-661 | `AVPlayerItem.currentDate` (AVPlayerItem.h:359-362) | Yes, up to 38.6 ms off main, up to 68.8 ms on main | `SbPlayerBridge::GetStartDate` (sbplayer_bridge.cc:635-647), which has no callers at HEAD (`git grep GetStartDate HEAD`) | Low |
| duration | `duration` :663-676 | `status`, `currentItem.status`, `currentItem.duration` | No (≤297 us, earlier session) | `GetMediaTime` duration callback (starboard_renderer.cc:555-559), `OnUrlPlayerInitialized` (:699) | Event-like |
| frame_width/height | ivars written on main (:709-711, :895-897) | `presentationSize`, read on main | No | `GetVideoResolution` (sbplayer_bridge.cc:612-632), a second SbPlayerGetInfo call per tick, then `UpdateUrlPlayerVideoResolution` (starboard_renderer.cc:665-687) | Low |
| is_paused / playback_rate / volume | :550-552, :562-564, :577-579 | `timeControlStatus`, `rate`, `volume` | No (≤28 us, earlier session) | None in `media/starboard` | None |
| dropped / total frames | ivars from the access-log timer on main (:839-893) | access log | No | `UpdateStatistics` (starboard_renderer.cc:1108-1150) | About 1 s already |
| corrupted_video_frames | constant 0 | none | No | none | none |
| (extra info) buffer range | `bufferRange` :597-622, via `SbUrlPlayerGetExtraInfo` | `loadedTimeRanges` (AVPlayerItem.h:493) | No: ≤62 us even when read first (section 6.3) | `GetMediaTime` (starboard_renderer.cc:563-575) | n/a |

## 4. Layer decision

The fix belongs in `SBDApplicationPlayer` (`application_player.mm`).

- It owns the AVPlayer, the seek ticket, the seek completion and teardown
  (`application_player.mm:344-387`, `:624-657`, `:684-689`, `:797-818`). Only
  it sees when a seek is issued and when it completes.
- It is the URL player's counterpart of `SbPlayerPrivateImpl`, which is where
  the non-URL player keeps its media time cache.

The other layers are wrong:

- `player_get_info.mm` is a stateless mapping from `SBDApplicationPlayer`
  properties to `SbPlayerInfo` (`:37-91`). State there would still need seek
  hooks from the wrapper.
- `StarboardRenderer` is shared with non-URL playback and is a client of the
  contract. Any call into GetInfo blocks, so it cannot avoid the stall without
  moving Starboard calls to another thread. That would hide a platform bug in
  Chromium-side code and risk changing non-URL behaviour.

## 5. Recommended design

Two independent, reviewable steps, both in `application_player.mm` only.
`player_get_info.mm`, `StarboardRenderer` and the bridge do not change.

### Step 1: media time (`currentMediaTime`)

Read the item's timebase instead of `AVPlayer.currentTime`, and report the
seek target while a seek is in flight.

- New ivars under `@synchronized(self)`: `_seekTime`, `_seekTicket`,
  `_seekPending`.
- `seekTo:ticket:` (StarboardRenderer thread) sets them before dispatching to
  main. This mirrors `SbPlayerPrivateImpl::Seek` (`player_internal.cc:70-78`).
- The seek completion clears `_seekPending` when `_seekTicket` still equals the
  ticket captured when the seek was issued, before it reports Presenting.
- `currentMediaTime` returns `_seekTime` while pending. Otherwise it returns
  `CMTimebaseGetTime(_player.currentItem.timebase)` converted with
  `CMTimeConvertScale(t, 1000000, kCMTimeRoundingMethod_Default)`. This also
  removes the float conversion (REPORT issue 11).

Why the timebase:

- It is cheap: 3,030 samples, `currentItem` + `timebase` +
  `CMTimebaseGetTimeAndRate` together at most 184 us and never over 1 ms, while
  `currentTime` in the same calls blocked up to 70.5 ms (section 6.1).
- It is accurate in steady playback: 2,078 samples at rate 1 outside a seek.
  62 differ from `currentTime` by more than 2 ms, all within 300 ms after a
  seek completes (the post-seek dip below). Of the other 1,950, 2 differ by
  more than 2 ms, both at playback start (negative time, section 8).
- It stops by itself on a stall and at end of stream (rate 0, time frozen at the
  stall or end position, section 6.2). The cache design needed extra code for
  both.
- No extrapolation, no observer, no re-anchoring on rate changes.

Why the seek override is still needed: the timebase keeps the pre-seek position
until the seek completes (in 81 of 87 in-flight samples it was not at the
target, section 6.1). Without the override, the pre-seek time would leak into
GetInfo. This is the same pre-seek leak as REPORT issue 6, and on the simulator
it is not entirely new: at HEAD, 21 of 87 in-flight samples had `currentTime`
not at the target, and the first blocked read after a seek often returned the
pre-seek position (for example `ct=501.307` for a seek to 100). StarboardRenderer
hides that today by reporting `seek_time_` while HAVE_NOTHING.

Size: +46 / -5 lines. Sketch: `getinfo-fix/step1-media-time.diff`.

### Step 2: `currentDate`

Superseded: the current proposal is `start_date = 0` (option B, section 0).
The cache design below is kept as the follow-up option A.

The timebase has no date. `AVPlayerItem.currentDate` blocks on any thread
(section 6.4), so it must not run on the GetInfo thread. Read it on a private
serial queue from a periodic time observer and cache the date of media time 0.

- `addPeriodicTimeObserverForInterval:CMTimeMake(1, 1) queue:<private serial
  queue>` in `assetTracksLoadedForAsset:`. The header requires a serial queue
  (AVPlayer.h:444) and retaining the token (:447).
- The block reads `currentDate` and `currentItem.currentTime` (both live; they
  may block, but only that queue) and stores
  `_startDate = date - time` under the lock.
- A sample is kept only if no seek was pending when the block started and the
  seek ticket is unchanged when it finishes. During a seek the two reads can
  disagree (section 6.2). Using the live `currentTime` instead of the block's
  `time` argument matters, because the observer callback at seek issue carries
  the stale pre-seek time.
- `currentDate` returns `_startDate + currentMediaTime / 1e6`, or 0 if there is
  no mapping. GetInfo's existing math (`player_get_info.mm:71-79`) then yields
  `_startDate` as `start_date`, stable across seeks.
- `removePlayerNotifications` calls `removeTimeObserver:` on main before
  `shutdownPlayer`. An in-flight block may still finish after removal
  (AVPlayer.h:466-468); it only holds weak references, so it is harmless. No
  `dispatch_sync`, which would block main behind a `currentDate` read.

Size: +68 / -1 lines on top of step 1. Sketch: `getinfo-fix/step2-current-date.diff`.

A smaller alternative for step 2 is to report `start_date = 0` always. No
Chromium code reads it today, but it changes Starboard API output for streams
with dates, so it needs an owner decision.

### Lock

Both steps use `@synchronized(self)`, which is this file's existing pattern
(`application_player.mm:679`, `:714`, `:735`). The other sections under that
lock only post a task (`SbPlayerBridge::PlayerStatusCB`, sbplayer_bridge.cc:1418-1430).
The new sections call nothing under the lock, so there is no lock-order risk.

### Rejected alternatives

- **Cache + periodic observer + extrapolation for media time (the first
  version of this proposal, `getinfo-fix/rejected-v1-cache.diff`).** It works,
  but it is about twice the code. The experiments showed that the observer's
  stop callbacks at a stall and at end of stream still report
  `timeControlStatus == Playing` and `rate == 1` (section 6.2), so it would
  also need freezes in `playbackStalled:` and `playerItemDidReachEnd:`. The
  timebase gives the same result with less code.
- **Timebase without the seek override.** It reports the pre-seek position for
  the whole seek (section 6.1).
- **Observer on the main queue.** `currentTime` and `currentDate` on main block
  up to 72.9 ms and 68.8 ms (section 6.4). Main is the UI thread.
- **Polling `currentTime` from a main-thread timer, or `dispatch_sync` to main
  from GetInfo.** Both block main, and the second risks deadlock.
- **Caching or moving GetInfo off-thread in `StarboardRenderer`.** Wrong layer
  (section 4).

## 6. Experiment results

All runs are on the simulator (Apple TV 4K 3rd gen, UDID 011B3A91...), build
`out/tvos-arm64-simulator_qa`, stream `x36xhzz` (VOD, 634.6 s), test page
`hls-seek-ticket-test.html`. Probes are switched per run with the environment
variable `SIMCTL_CHILD_ABH_PROBE` (section 12), so runs without a flag behave
like the plain tracing build. All seek-case runs passed (PASS 3 / FAIL 0).

| Log (`runs/`) | Probes | Query | frozenReadyMs |
|---|---|---|---|
| `getinfo-tb-single.log` | tb | case=single&runs=3 | 202, 262, 210 |
| `getinfo-tb-double.log` | tb | case=double&runs=3 | 231, 224, 220 |
| `getinfo-tb-triple.log` | tb | case=triple&runs=3 | 217, 211, 220 |
| `getinfo-tbobs-triple.log` | tb, obs | case=triple&runs=3 | 221, 215, 219 |
| `getinfo-obs-single.log` | obs | case=single&runs=3 | 267, 264, 257 |
| `getinfo-obsreads-single.log` | obs, obsreads | case=single&runs=3 | 216, 211, 222 |
| `getinfo-obs-stall.log`, `getinfo-tbobs-stall.log` | obs (+tb) | via `stall_proxy2.py 4 60`, start=1&watch=80 | n/a |
| `getinfo-obs-end.log`, `getinfo-tbobs-end.log` | obs (+tb) | start=625&watch=20 | n/a |
| `getinfo-obs-destroy.log` | obs, obsreads | `probe.html?case=destroy` | n/a |
| `getinfo-main-single.log` | main | case=single&runs=3 | 219, 217, 270 |
| `getinfo-xrfirst-single.log` | xrfirst | case=single&runs=3 | 208, 221, 274 |
| `getinfo-gidatefirst-single.log` | gidatefirst | case=single&runs=3 | 205, 217, 256 |
| `getinfo-date-*.log` | various | src via `probe/date_proxy.py` (adds `EXT-X-PROGRAM-DATE-TIME:2026-12-10T00:00:00Z`), case=single&runs=3 | 202-267 |

Analysis scripts: `probe/an_tb.py` (timebase vs `currentTime` around seeks) and
`probe/an_obs.py` (observer callbacks around seeks).

### 6.1 Timebase read from the GetInfo thread (`PROBE getinfo` lines)

The probe reads `currentItem`, `timebase`, `CMTimebaseGetTimeAndRate`, then
`currentTime`, timing each, at the start of every `SbPlayerGetInfo`.

- Cost: max `item_us` 136, `timebase_us` 133, `tbget_us` 155, sum of the three
  at most 184 us over 3,030 samples. `ct_us` in the same calls: max 70,467 us,
  47 samples over 1 ms. The timebase read is cheap exactly when `currentTime`
  blocks (for example `tb-single`: `tbget_us=1 ct_us=38089`).
- During a seek: the first read after the seek is issued shows
  `tb_t=501.307 tb_rate=1`, then `tb_t=501.307 tb_rate=0` while `currentTime`
  already says 100. The timebase reaches the target only at the completion.
  In-flight samples not at the target: single 12/14, double 27/29, triple 42/44.
- Right after completion and rate 1: the timebase is 6.0 to 22.6 ms below the
  target for up to 110 ms (`tb_t=99.9932` vs target 100). `currentTime`
  reports the target in the same calls.
- Steady playback: |timebase - currentTime| ≤ 2 ms outside the dip, except 2
  samples at playback start (`tb_t=-0.0211604 tb_rate=1 ct=0`,
  `getinfo-tb-single.log`).
- Caveat: the probe called `CMTimebaseGetTimeAndRate`; the sketch uses
  `CMTimebaseGetTime`. The cost of the latter is not measured separately.

### 6.2 Periodic time observer, 200 ms, private serial queue (`PROBE observer` lines)

- Fires on the private queue (`main=0`).
- Seek: fires about 0.7 ms after `seekToTime:` returns, with the stale pre-seek
  time and `tcs=0 rate=0` (for example `t=501.45` for a seek to 100). Fires
  again with `t=target tcs=1 rate=1` when rate 1 is set, before completion.
  After completion it fires with `t=target tcs=2` 11 to 66 ms later, then every
  200 ms. No stale callback arrived after a completion in single or triple runs
  (`an_obs.py`).
- Playback start: `tcs=2 rate=1` callback at the start (above).
- Stall (`getinfo-obs-stall.log`, `getinfo-tbobs-stall.log`): one callback at
  the stop position (`t=39.8946`) about 30 ms before `playbackStalled`, but with
  `tcs=2 rate=1`. No further callbacks during the stall. The timebase showed
  `tb_rate=0`, time frozen at 39.8951, for the rest of the run.
- End of stream (`getinfo-obs-end.log`, `getinfo-tbobs-end.log`): one callback
  at `t=634.198` with `tcs=2 rate=1`, 3 ms before `playerItemDidReachEnd`. None
  after. The timebase showed `tb_rate=0` at 634.198 right after.
- Reads inside the block: `currentTime` up to 72.1 ms, `currentDate` read first
  up to 70.7 ms (`getinfo-obsreads-single.log`, `getinfo-date-obsdatefirst.log`).
  The block itself stalls; the status and rate reads took up to 2,699 us
  (`getinfo-tbobs-stall.log`).
- Effect on others: GetInfo `SLOW` lines (4-7 per run) and frozenReadyMs stayed
  in the same range with and without the observer. No delay was observed
  elsewhere.
- Teardown (`getinfo-obs-destroy.log`): `removeTimeObserver:` in `destroy` on
  main, no exception, no callbacks after `destroy`.

### 6.3 `loadedTimeRanges` (`PROBE extrainfo`, `PROBE getinfo-first what=bufferRange`)

`bufferRange` never took more than 10 us in `SbUrlPlayerGetExtraInfo`. In normal
runs it always runs after GetInfo's blocking `currentTime`, so the `xrfirst`
run read it first in the GetInfo call: max 62 us, while the `currentTime` read
right after it blocked up to 46.5 ms. It does not block.

### 6.4 `currentTime` and `currentDate` on main (`PROBE main read`), and `currentDate` off main

- Main, `currentTime` first: right after `seekToTime:` 33.7 to 72.9 ms; from a
  100 ms main timer up to 30.1 ms; in the completion ≤225 us
  (`getinfo-main-single.log`, `getinfo-date-main.log`). The probe adds reads on
  main, so these runs were separate from the others.
- Main, `currentDate` first: right after `seekToTime:` 35.6 to 68.8 ms; from the
  timer up to 25.2 ms (`getinfo-date-maindatefirst.log`).
- GetInfo thread, `currentDate` first: up to 37.7 ms (no date mapping) and
  38.6 ms (with mapping); the `currentTime` read right after it is then fast
  (`getinfo-gidatefirst-single.log`, `getinfo-date-gidatefirst.log`). The two
  getters usually share one block, and whichever runs first pays. Not always:
  with a date mapping, 2 of 7 blocked calls blocked in both reads
  (`first_us=38554 then_ct_us=32093`, `getinfo-date-gidatefirst.log`).
- With the date proxy, `currentDate - currentTime` was 1796860800.000 ±0.0003 s
  (2026-12-10T00:00:00Z, the injected tag) in steady state: within 0.5 ms
  (max deviation 453 us) in 133 of 134 full-precision samples. Three date logs
  print the date in `%g` format and cannot be used for this. Samples taken at
  seek issue were off by hundreds of seconds.

### 6.5 Default `actionAtItemEnd`

`PROBE actionAtItemEnd=1` (`AVPlayerActionAtItemEndPause`, AVPlayer.h:270-271)
in all 19 runs.

### 6.6 Build questions

- `#include "starboard/common/time.h"` in `application_player.mm` builds, and
  `gn check out/tvos-arm64-simulator_qa "//starboard/tvos/shared/*"` reports
  "Header dependency check OK". The final design no longer needs this include.
- Step 1 and step 2 sketch files pass `-fsyntax-only` with the real compile
  command for `application_player.o` (which uses `-Werror`).

## 7. Final sketch

Files in `getinfo-fix/`:

- `step1-media-time.diff`: against HEAD.
- `step2-current-date.diff`: against step 1.
- `application_player.mm.step1`, `application_player.mm.step1+2`: full files.
- `rejected-v1-cache.diff`: the first proposal, kept for reference.

Step 1 outline (`application_player.mm`):

1. Ivars `_seekTime`, `_seekTicket`, `_seekPending`, documented as protected by
   `@synchronized(self)`.
2. `seekTo:ticket:`: under the lock, set the three ivars; then dispatch to main
   as today.
3. `setCurrentMediaTime:`: capture `const int seekTicket = _ticket;` before
   `seekToTime:`. In the completion, under the lock, clear `_seekPending` if
   `_seekTicket == seekTicket`, then report Presenting as today.
4. `currentMediaTime`: return `_seekTime` while pending; else read the item's
   timebase, return 0 with no timebase, -1 for a non-numeric time, else the
   time in microseconds via `CMTimeConvertScale`.

Step 2 outline:

1. Ivars `_dateObserver`, `_dateObserverQueue`, `_startDate`.
2. `initWithUrl:...`: create the serial queue.
3. `assetTracksLoadedForAsset:`: add the 1 s periodic observer on that queue;
   the block calls `updateStartDate:` with a weak player.
4. New `updateStartDate:`: check pending and remember the ticket under the
   lock; read `currentDate` and `currentItem.currentTime`; under the lock, store
   `date - time` (or 0) only if not pending and the ticket is unchanged.
5. `currentDate`: `_startDate + currentMediaTime / 1e6`, or 0.
6. `removePlayerNotifications`: `removeTimeObserver:` and clear the token.

## 8. Risks and edge cases

Added after verification (`GETINFO-FIX-VERIFICATION.md`):

- **Latest seek ends with `finished=NO`.** Forced with a temporary
  `cancelPendingSeeks` probe (HEAD never calls it): 6 of 6 completions had
  `finished=NO` and the latest ticket. The timebase kept the old position
  (1.935 s, rate 0) for about 60 ms while playback moved to the target
  (300 s). With step 1 as sketched, GetInfo would jump back for 60-190 ms.
  The hold-until-reached amendment (section 0) avoids it. A mid-seek network
  failure gave no completion within 7 s, so it does not trigger this.
- **Timebase lag after a rate change.** Small: rate 0 visible after 1.6-7.3 ms,
  rate 1 after 10-18 ms. No overshoot after a pause; GetInfo settled within one
  125 ms tick. The review's 31-72 ms figure came from already-blocked calls.
- **Negative time at playback start.** -7.5 to -15.8 ms in 4 more logs. Clamp
  at 0.

Original list:

- **Post-seek dip.** After completion the timebase is 6.0-22.6 ms below the
  target for up to 110 ms. StarboardRenderer reports it once Presenting arrives;
  PipelineImpl holds the last value (pipeline_impl.cc:1552), so the page sees
  the target until playback passes it. Expect `CLAMPED` lines of up to about
  20 ms after each seek.
- **Precision.** Integer microseconds via `CMTimeConvertScale` (fixes issue 11
  on this path). `start_date` is a double of seconds since 1970; its resolution
  near 1.8e9 s is about 0.24 us.
- **Seek jump and stale value.** While a seek is pending, GetInfo returns the
  target, like the non-URL player. This also covers the device case where
  AVPlayer keeps the pre-seek time for about 800 ms (REPORT issue 6).
- **Dropped seeks.** If a seek never completes (`application_player.mm:625-630`
  or `:649-653`, REPORT issue 7), GetInfo stays at the target until the next
  seek. Today such a seek hangs anyway; the report shows these paths are not
  reachable from Chromium (B10).
- **Seek cancelled by teardown.** The completion may not run (REPORT D16). The
  player is being destroyed, so the pending value is never read again.
- **Paused and stalled playback.** The timebase rate is 0 and the time is
  frozen (6.2). No extra code.
- **Live streams and `currentDate`.** The date is refreshed every second and on
  time jumps. It was tested only with a VOD stream with one injected
  `EXT-X-PROGRAM-DATE-TIME`, so changes in the mapping during live playback are
  not covered by any run.
- **Remaining off-main AVPlayer reads.** `_player`, `currentItem` and the
  timebase are read on the StarboardRenderer thread, as `duration`, `paused`,
  `rate` and `volume` already are. Since tvOS 16 these may be used off main
  (AVPlayer.h:151); the deployment target is 18.4, because tvOS builds require
  `use_blink` (`mobile_config.gni:128-129`), which selects 18.4 in
  `build/config/ios/ios_sdk_overrides.gni:13-16`. The unlocked `_player` read
  while main sets it to nil in `shutdownPlayer` (:800) is an existing race
  (REPORT D17) that this change does not make worse.
- **Timebase blocking under other conditions.** The SDK does not document
  `CMTimebaseGetTime` or `AVPlayerItem.timebase` as non-blocking (CMSync.h:549-555,
  AVPlayerItem.h:392-396). The evidence is only measurement (section 11).

- **Seek before Initialized, or while not ready to play (review note, not tested).** Step 1 sets `_seekPending` in `seekTo:ticket:` on the caller thread, before the main-queue block checks `initialized` (HEAD `application_player.mm:649-653`) or the not-ready path in `setCurrentMediaTime:` (`:625-630`). Both drop the seek without a completion, so `_seekPending` stays true. `currentMediaTime` then keeps returning that target until a later seek completes.
  - Chromium cannot reach these paths (REPORT.md B10 and F).
  - nplb `SbUrlPlayerPrepareTest.SeekBeforeInitializedIsIgnored` (`starboard/nplb/url_player_create_test.cc:398-416`) does reach the first one. It seeks to 0 and does not read GetInfo before the second seek, so it cannot tell the variants below apart. A new test with a non-zero target is needed.
  - Proposal: keep setting the flag synchronously in `seekTo:ticket:`, and clear it on both early returns only if it still belongs to the dropped seek. In the seek block, before `return` at `:652`: under the lock, if `_seekTicket == ticket`, clear `_seekPending`. In `setCurrentMediaTime:`, before `return` at `:629`: compare `_seekTicket == _ticket` under the lock. Not in the sketch diffs yet. See GETINFO-FIX-ARCHITECTURE.md 6.2.
  - Rejected: setting the flag inside the main-queue block after the `initialized` check. GetInfo would return the pre-seek timebase until the block runs on main, which is the leak the override exists to remove. It would also let seek A's completion clear the flag after seek B was issued, once PR 14549 lands.
- **Negative time at playback start.** The timebase read -21.2 ms while `currentTime` read 0 (two samples, `getinfo-tb-single.log`). The sketch would report a negative `current_media_timestamp`. PipelineImpl clamps it on the Chromium side (`pipeline_impl.cc:1386`, `:1552`), but the Starboard value would still be negative. Proposal: clamp to 0 in `currentMediaTime`. Not in the sketch yet.

## 9. Interaction with PR 14549

PR 14549 ("tvos: Drop completions of superseded URL seeks", branch
`next/tvos-url-player-drop-superseded-seeks`) edits the same completion handler
in `setCurrentMediaTime:`. It:

- adds `const int seekTicket = _ticket;` before `seekToTime:`;
- moves the completion body into `dispatch_async(dispatch_get_main_queue(), ...)`;
- returns early if `seekTicket != strongSelf->_ticket`, then reports Presenting.

Proposal:

- Land PR 14549 first and rebase step 1 on it. Reuse its `seekTicket` instead
  of adding a second capture.
- Clear `_seekPending` inside the PR's main-queue block, after its ticket check
  and before `updatePlayerState:kSbPlayerStatePresenting`. Compare against
  `_seekTicket` (written on the caller thread in `seekTo:ticket:`), not
  `_ticket` (written on main). If a newer `SbPlayerSeek` has been called but its
  block has not reached main yet, `_ticket` is still the old value and only
  `_seekTicket` keeps the pending state.
- Together: Presenting is reported only for the final seek, and GetInfo reports
  that seek's target until then. StarboardRenderer leaves HAVE_NOTHING only when
  the timebase is already at the target.

If step 1 lands first, the PR rebases onto the `seekTicket` capture and the
pending clear; the two hunks conflict but do not disagree.

## 10. Verification plan

Build `ninja -C out/tvos-arm64-simulator_qa cobalt -j14`, install, keep the
`[ABHIJEET][SEEK]` tracing, and drop the probes (section 12).

| # | Run | Pass criteria |
|---|---|---|
| 1 | Step 1 only. `run_sim.sh <name> "case=single&runs=3"`, then `double`, `triple` | Page PASS 3 in each. No `SbPlayerGetInfo SLOW` line with `currentTime_us` over 1 ms. frozenReadyMs within this session's baseline (≤274 ms). Any `CLAMPED` line within 25 ms below the seek target. |
| 2 | Step 1 + 2, same three runs | As 1, and zero `SbPlayerGetInfo SLOW` lines. |
| 3 | Stall: `stall_proxy2.py 4 60`, `run_url.sh ... start=1&watch=80 200 "Watch done"` | `GetMediaTime` time stops within 1 frame of the `playbackStalled` position. |
| 4 | End: `run_url.sh ... start=625&watch=20 120 "Watch done"` | `GetMediaTime` time stops at 634.198 s, not later. |
| 5 | Destroy: `probe.html?case=destroy` | No `SLOW` line before `~StarboardRenderer`; no exception from `removeTimeObserver:`. |
| 6 | Date: `probe/date_proxy.py` on 8092, `case=single&runs=3` | `start_date` equals 2026-12-10T00:00:00Z in Windows-epoch microseconds within 1 ms, constant across seeks. |
| 7 | nplb: add a test to `SbUrlPlayerPrepareTest` (`starboard/nplb/url_player_create_test.cc`, fixture class from :180, tests at :355-415) that calls `SbPlayerGetInfo` right after `SbPlayerSeek(x)` and after Presenting | Reports exactly x before Presenting; within 25 ms of x right after. |
| 8 | Device (when a device build exists) | Same as 1-5; GetMediaTime never reports the pre-seek position during a seek. |

## 11. Still UNVERIFIED, and why

- **Device behaviour.** No device runs exist. `out/tvos-arm64-device_qa/args.gn`
  was empty during the experiments. It now has content (modified Dec 9 22:16) and
  a `cobalt.app` (Dec 10 00:01) exists there, but it has not been run. This
  covers timebase cost and seek behaviour on device, block sizes on device, and
  observer behaviour on device.
- **The slow-seek regime (400-600 ms blocks).** AVPlayer seeks were fast this
  session (median 113.5 ms excluding startup seeks), so the timebase was measured cheap only during
  32-70 ms blocks.
- **That `CMTimebaseGetTime` never blocks.** It is not documented. It is only
  measured, in the fast regime: max 187 us alone over 671 calls, max 200 us
  with the item and timebase reads.
- **What triggers the 400-600 ms blocks.** Not reproduced. Seeks slowed to
  1.3-1.5 s by network delay still blocked at most 27 ms, so a long seek alone
  is not the trigger.
- **FairPlay content.** The simulator cannot play FairPlay, so timebase and
  observer behaviour with encrypted streams is not tested.
- **Real live streams with changing date mappings.** Only an injected,
  constant `EXT-X-PROGRAM-DATE-TIME` on VOD was tested.
- **Why the getters block.** This is inside AVFoundation. Rate changes and
  seeks both trigger it (verification item 2).
- **Other consumers of `start_date`.** None in this checkout; outside code was
  not searched.

## 12. Temporary probe logs to revert

All probes are marked `// [ABHIJEET] PROBE`. They sit on top of the earlier
`[ABHIJEET][SEEK]` tracing. Most are inert unless `ABH_PROBE` is set in the
app's environment (`SIMCTL_CHILD_ABH_PROBE=<flags> run_sim.sh ...`); flags are
`tb`, `obs`, `obsreads`, `datefirst`, `main`, `maindatefirst`, `xrfirst`,
`gidatefirst`. Always on: the `actionAtItemEnd` log (once per player), the
extra-info log (every 50th call or over 1 ms), and the call to
`abhProbeGetInfo` (returns early without flags).

| File | What |
|---|---|
| `starboard/tvos/shared/media/application_player.mm` | `#include "starboard/common/time.h"` and `AbhProbeEnabled()` at the top |
| same | ivars `_abhObsToken`, `_abhObsQueue`, `_abhMainTimer` |
| same | `assetTracksLoadedForAsset:`: `actionAtItemEnd` log, log-only periodic observer, main-thread read timer |
| same | `setCurrentMediaTime:`: main read after `seekToTime:` returns and in the completion |
| same | new methods `abhProbeMainRead:force:` and `abhProbeGetInfo` |
| same | `removePlayerNotifications`: removes the probe observer and timer |
| `starboard/tvos/shared/media/player_get_info.mm` | category declaration `SBDApplicationPlayer (AbhProbe)`; call to `abhProbeGetInfo` at the start of the URL branch of `SbPlayerGetInfo` |
| `starboard/tvos/shared/media/url_player_get_extra_info.mm` | `pthread.h`/`time.h` includes; timing around `bufferRange` in `SbUrlPlayerGetExtraInfo` |

The verification run added more probes, marked `// [ABHIJEET] PROBE (verify)`,
in `application_player.mm`, gated by `ABH_PROBE` flags `first0`, `tb`
(extended), `ratelag`, `ctpoll` and `tbpoll`. The temporary `cancelseek` probe
was removed again. Details: `GETINFO-FIX-VERIFICATION.md`.

The probes alone are in `getinfo-fix/getinfo-probes-only.patch`. To remove only
them: `patch -R -p1 < seek-investigation-20261209/getinfo-fix/getinfo-probes-only.patch`
from the repo root. `seek-tracing-logs.patch` was regenerated with `git diff`
and now contains both the tracing and the probes.

# Verification of GETINFO-FIX-ARCHITECTURE.md open items

- Date: 2026-12-10. Branch `main_dec_9`, HEAD `ae64fb7e1b852`, tvOS simulator only
  (Apple TV 4K 3rd gen, `out/tvos-arm64-simulator_qa`).
- Inputs: `GETINFO-FIX-ARCHITECTURE.md` (sections 3.2, 3.3, 6.1, 11, 12, 13, 15) and
  `GETINFO-FIX-ARCHITECTURE-REVIEW.md`.
- Logs: `runs/verify-*.log` (18 files). Scripts: `probe/verify_*.py`, `probe/verify_drive.sh`,
  `probe/apply_verify_probes.py`, `probe/fail_proxy.py`, `probe/probe.html`.
- Every probe is log-only, marked `// [ABHIJEET] PROBE (verify)` and gated by
  `SIMCTL_CHILD_ABH_PROBE`, except the item 6 action probe, which was removed again (see the end).
- Session baseline: 43 non-startup seeks in the fast runs, median 102.7 ms, range 23.1 to
  147.4 ms (`seekToTime completion finished=1`, field `since_issue_us`). frozenReadyMs 159 to
  257 ms in 18 page runs. This is the fast regime again.

## Summary

| Item | Claim | Verdict |
|---|---|---|
| 0 | The getters left in GetInfo after the fix do not block when read first | VERIFIED (fast regime) |
| 1 | `CMTimebaseGetTime` itself is cheap | VERIFIED (fast regime) |
| 2 | Cause of the blocks: rate change, seek, or both | Both. A rate change alone and a seek alone each block |
| 3 | The timebase lags a rate change by 31 to 72 ms; a pause over-reports | WRONG as stated. The lag is 1.6 to 7.3 ms for rate 0; no overshoot |
| 4 | In the slow regime the fix would shorten the post-seek freeze (3.3) | Stall of updates VERIFIED; "the fix would shorten the freeze" WRONG on these logs |
| 5 | Timebase cheap during the 400 to 600 ms regime | Still UNVERIFIED. Regime not reproduced |
| 6 | Latest seek can finish with `finished=NO` and no newer seek | VERIFIED via `cancelPendingSeeks`; the timebase then shows the old position |
| 7 | Negative timebase at start | VERIFIED again |

## Item 0: first-read cost of the remaining getters

Claim (section 12 run 0, review row 7): after the fix, `-duration` (`_player.status`,
`currentItem.status`, `currentItem.duration`), `timeControlStatus`, `rate` and `volume` become the
first AVFoundation reads in `SbPlayerGetInfo`; nobody measured whether they block.

Method: probe `first0` at the start of `SbPlayerGetInfo` (before any other AVFoundation read)
times each getter in order, then `currentTime`. Runs: `case=single`, `double`, `triple`, 3 runs
each, which include startup. Script: `probe/verify_first0.py`.

Evidence: `runs/verify-first0-{single,double,triple}.log`, lines `PROBE first0 status_us=`.
1,001 complete samples (one line was cut by log interleaving and skipped).

| Getter | max us | p50 | p99 | > 1 ms |
|---|---|---|---|---|
| `_player.status` | 74 | 1 | 13 | 0 |
| `currentItem.status` | 31 | 1 | 8 | 0 |
| `currentItem.duration` | 810 | 0 | 2 | 0 |
| `timeControlStatus` | 36 | 1 | 7 | 0 |
| `rate` | 21 | 1 | 2 | 0 |
| `volume` | 18 | 0 | 1 | 0 |
| `currentTime` read after them | 46,660 | 7 | 33,358 | 25 |

The one 810 us sample: `PROBE first0 status_us=10 item_status_us=6 duration_us=810 ... then_ct_us=50 ... ticket=27`
(`verify-first0-triple.log`), during steady playback, not near a block.

Verdict: VERIFIED for the fast regime. None of the six getters blocked, while `currentTime`, read
right after them in the same calls, still blocked up to 46.7 ms. No cache is needed for them.
Not measured in the slow regime (item 5) or on device.

## Item 1: cost of `CMTimebaseGetTime` alone

Claim (6.1, 11, 13): the earlier probe timed `CMTimebaseGetTimeAndRate`, not `CMTimebaseGetTime`,
which the sketch uses.

Method: probe `tb` now calls `CMTimebaseGetTime` alone, then `CMTimebaseGetRate` alone, then the
old `CMTimebaseGetTimeAndRate`, then `currentTime`. Logged as
`PROBE tbonly gettime_us= getrate_us=` next to the existing `PROBE getinfo` line. Script:
`probe/verify_tbonly.py`.

Evidence: `runs/verify-tb-single.log`, `verify-tb-triple.log` (671 calls):

- `CMTimebaseGetTime`: max 187 us, p50 2, p99 24, 1 sample above 100 us, 0 above 1 ms. The
  187 us sample: `PROBE tbonly gettime_us=187 getrate_us=1 t=104.621 rate=1` (steady playback).
- `CMTimebaseGetRate`: max 9 us.
- `currentItem` + `timebase` + `CMTimebaseGetTime`: max 200 us.
- `currentTime` in the same calls: max 52,747 us, 22 above 1 ms.

Also `verify-slow-latency-single.log` and `verify-slow-cpuload-single.log` (740 calls):
`CMTimebaseGetTime` max 45 us; `currentTime` max 49,419 us.

Verdict: VERIFIED for the fast regime and for 1.3 to 1.5 s network-bound seeks. Not measured
during a 400 to 600 ms block (item 5). Note: in these logs the field `tbget_us` measures only
`CMTimebaseGetTimeAndRate`, after the two new reads.

## Item 2: cause of the blocks

Claim (13, review row 4): the logs cannot tell whether the blocks follow the rate change or the
seek.

Method: probe `ctpoll`, a private serial queue that reads the timebase and `currentTime` every
10 ms and logs every read over 2 ms. It is independent of GetInfo timing. Each block is placed
against the actual AVPlayer rate changes (`setPlaybackRate X` with `avplayer_rate` different from
X), seek issue on main (`seekTo (main queue)`) and completion. New page cases in
`probe/probe.html`:

- `case=pauseplay`: `pause()` and `play()` 3 times, no seek.
- `case=pausedseek`: `pause()`, then seek to 300 and to 100 while paused (rate already 0, so
  `PrepareForSeek` changes nothing), then `play()`.

Script: `probe/verify_cause.py`. Logs: `runs/verify-ctpoll-pauseplay.log`,
`verify-ctpoll-pausedseek.log`, `verify-ctpoll-single.log`. Grep: `PROBE poll `.

| Event | Followed by a `currentTime` block | Size |
|---|---|---|
| Rate 1 to 0, no seek (pause) | 4 of 4 (3 pauseplay, 1 pausedseek), starting 1 to 7 ms after the rate change | 24.7, 29.5, 31.7, 32.9 ms |
| Rate 0 to 1, no seek (play) | 3 of 3 in pauseplay, starting 2 to 8 ms after | 6.8, 7.2, 11.4 ms |
| Rate 0 to 1 after seeks made while paused | 0 of 1 (no block over 2 ms within 250 ms) | none |
| Seek with the rate already 0 | 2 of 2, starting 2 to 20 ms after issue | 34.7 ms (to 300); 22.5 ms then 3.5 ms (to 100) |
| Seek while playing (rate 0 + seek within 1 ms) | 6 of 6 in `ctpoll-single`, starting 1 to 5 ms after | 46.8 to 66.5 ms |
| Rate 1 set while that seek is in flight | 6 of 6, 11 to 21 ms after | 9.9 to 14.1 ms |
| Around that seek's completion | 6 of 6, 26 to 61 ms after rate 1 | 7.9 to 27.0 ms |

Example lines (`verify-ctpoll-pauseplay.log`, script output):
`block 32.9 ms ct=5.94044 after: ... rate0 -4 ms` and
`block 7.2 ms ct=5.96324 after: ... rate1 -8 ms`.
`verify-ctpoll-pausedseek.log`: `block 34.7 ms ct=300 after: ... seek(target 300s) -20 ms`.

Verdict: both causes, now separated. A rate change alone blocks (pause 25 to 33 ms, play 7 to
11 ms), and a seek alone blocks (23 to 35 ms). A seek issued together with rate 0 gives the
largest blocks (47 to 67 ms). This does not change the design: the fix avoids `currentTime`
whatever the cause. It does mean a page pause without a seek also stalls the StarboardRenderer
thread today.

## Item 3: timebase lag after a rate change, and pause overshoot

Claim (11, review row 15, section 12 run 12): the timebase lags rate 0 by 31 to 72 ms, so a pause
without a seek over-reports by tens of ms.

Method:
- Probe `ratelag` reads the timebase on the same thread right after `_player.rate = X` returns,
  before anything else can block (`PROBE ratelag after_set`).
- Probe `tbpoll` reads only the timebase every 5 ms on a private queue and logs each change of
  `tb_rate` (`PROBE poll ... prev_tb_rate=`).
- Probe `tb` gives the GetInfo values.

Script: `probe/verify_ratelag.py`. Logs: `runs/verify-ratelag-pauseplay.log` (3 pause/play
cycles, no seek), `verify-ratelag-single.log` (3 single-seek runs).

Evidence:
- Right after the setter returns, the timebase still has the old rate in 22 of 23 rate changes
  (the other one is a rate 0 at startup when the timebase was already 0). The read took 1 to 20 us.
- The 5 ms poller sees the new rate after:
  - rate 0: 1.6 to 7.3 ms (9 of 9: 3 pauses, 6 pre-seek rate 0s);
  - rate 1 with no seek in flight (play): 9.9 to 18.3 ms (3 of 3);
  - rate 1 set while a seek is in flight: 90.3 to 97.9 ms (6 of 6), that is, at the completion;
  - first rate 1 at startup: 77 ms (pauseplay) and 873 ms (single, before the item was ready).
  Poller resolution is 5 ms.
- Overshoot after a pause with no seek (3 pauses, `verify-ratelag-pauseplay.log`): the largest
  GetInfo `ct`, GetInfo `tb_t` and `StarboardRenderer::GetMediaTime` value after the pause is
  equal to the final paused position (0.0 ms over). GetInfo reports the final position 35, 61 and
  97 ms after `setPlaybackRate 0`, within one 125 ms tick. Example:
  `pause at 596474322703 (no seek): final ct=2.9566 max GetInfo ct over final=0.0 ms`.
- AVPlayer stops 28 to 31 ms of media past the page's `pause()` position (page `pause() at
  t=2.926`, final 2.9566; 5.935 / 5.9655; 8.948 / 8.9761). This is the delay for the pause to
  reach AVPlayer, not a GetInfo overshoot, and it is the same at HEAD.

Verdict: WRONG as stated. The 31 to 72 ms in the review came from GetInfo calls that were already
blocked. Measured directly, the timebase picks up rate 0 within 1.6 to 7.3 ms, so the timebase
can over-report by at most that much media time after a pause. Section 12 run 12 passes on the
simulator: no forward overshoot, and GetInfo settles within one tick.

## Item 4: does the after-restart block explain the freeze (log analysis only)

Claim (3.3): in the slow regime, the block that starts after the seek to 100 s completes stalls
`OnTimeUpdate` for about 500 ms, and the fix would shorten the freeze.

Method: `runs/sim-single.log`, `sim-double.log`, `sim-triple.log`. These logs have no
`MojoRenderer::OnTimeUpdate` lines (0 matches). `StarboardRenderer::GetMediaTime` is used instead;
each `OnTimeUpdate` comes from one `GetMediaTime` through `MojoRendererService::UpdateMediaTime`.
Scripts: `probe/verify_item4.py` (gap around every block over 300 ms) and
`probe/verify_item4_frozen.py` (phases per seek to 100 s).

Evidence:
- All 9 after-restart blocks (438 to 584 ms): the `GetMediaTime` gap across the block is 567 to
  714 ms. Example from `sim-single.log`:
  `block 580 ms after-restart ... GetMediaTime gap 709 ms (sb 501.306 -> 100.0)`.
- The first `GetMediaTime` after each block returns exactly `sb=100` (9 of 9), and the time
  starts to advance only 253 to 259 ms after the block ends. In `sim-single.log` run 1:
  block end, then `sb=100`, `sb=100` (+0 ms), `sb=100` (+130 ms), `sb=100.046` (+259 ms).
  So AVPlayer's own clock was still at 100 s when the block ended; playback had not started
  during the block.
- Phases per seek to 100 s, from seek issue: completion 22 to 99 ms; block from 126 to 191 ms
  to 567 to 776 ms; first advancing `GetMediaTime` at 825 to 1,031 ms. frozenReadyMs in the same
  runs: 795 to 920.
- The 9 in-flight blocks (seek to 500 s) show the same pattern: time advances 253 to 260 ms after
  the block ends, at the completion.

Verdict:
- "Stalls OnTimeUpdate for about 500 ms": VERIFIED (567 to 714 ms without a media time update).
- "The fix would shorten the freeze": WRONG on these logs. After the block, `currentTime` still
  reads 100.0 and advances about 255 ms later. Without the block, GetInfo would report 100 s more
  often, but the time would not advance earlier. The freeze is set by when AVPlayer starts
  playing. This agrees with the review's verdict. Caveat: the timebase was not probed in that
  session, so this rests on `currentTime`.

## Item 5: slow regime with the timebase probe

Claim (12 run 11, 13): timebase reads stay cheap while `currentTime` blocks for hundreds of ms.

Method: two attempts with probe `tb`:
1. Network latency: `stall_proxy2.py 3 0.6` (0.6 s delay per segment after the first 3) on
   port 8091, `case=single&runs=3` (`runs/verify-slow-latency-single.log`, proxy log
   `verify-slow-latency-proxy.log`).
2. Host CPU load: 12 `yes` processes during `case=single&runs=3`
   (`runs/verify-slow-cpuload-single.log`).

Evidence:
- Latency run: seeks took 1,295 to 1,509 ms, but no long block. Max `SbPlayerGetInfo SLOW
  total_us=27110`; `currentTime` max 49,419 us; `CMTimebaseGetTime` max 45 us. During a 1.5 s
  in-flight seek, `currentTime` returned the target without blocking (`ct=500 ... ct_us=74`)
  while the timebase stayed at the old position with rate 0 (`tb_t=0.0965864 tb_rate=0`).
- CPU load run: seeks 70 to 110 ms, max SLOW 17.6 ms. Fast regime.

Verdict: still UNVERIFIED. The 400 to 600 ms regime did not reproduce. One new fact: long seeks
by themselves do not cause long `currentTime` blocks, so the earlier regime had another cause
(unknown). It also confirms again that the timebase holds the old position for the whole
in-flight seek, so the seek-target override is needed.

## Item 6: latest seek finishing with `finished=NO` and no newer seek

Claim (11, review row 17): possible but never observed.

Method:
- A temporary action probe `cancelseek` called `[_player.currentItem cancelPendingSeeks]` on
  main 30 ms after each non-zero seek was issued. Removed again after the runs.
- Network failure: `probe/fail_proxy.py 4` on port 8093 serves 4 segments, then answers 404 to
  every segment; page `case=seekonly` seeks to 300 s.

Evidence:
- `cancelPendingSeeks`: 6 of 6 completions arrived with `finished=0` and the latest ticket
  (`runs/verify-cancelseek-seekonly.log`, `verify-cancelseek-single.log`,
  `verify-cancelseek-tb-seekonly.log`). Example:
  `seekToTime completion finished=0 target_us=300000000 start_ticket=5 cur_ticket=5 ... since_issue_us=30727`.
- After that completion, `currentTime` read the target, but the timebase read the old position
  with rate 0 (`verify-cancelseek-tb-seekonly.log`):
  `PROBE getinfo tb_t=1.9353 tb_rate=0 ct=300` (2 samples, 58 ms after the completion), then
  `tb_t=300.031 tb_rate=1 ct=300.031` 187 ms after it. AVPlayer still moved to the target and
  played from there (page `t after 4s=303.79`).
- With the sketch, pending clears on that completion (ticket matches) and GetInfo would report
  1.9353 s for 60 to 190 ms, a backward jump, before returning to 300.
- Network failure: no completion at all within 7 s after the seek to 300 s
  (`runs/verify-failproxy-seekonly.log`; proxy log shows `FAIL 5` onward). The page stayed at
  300. With the sketch, pending stays set and GetInfo reports the target, which matches.
- HEAD never calls `cancelPendingSeeks`. The only item removal is
  `[_player replaceCurrentItemWithPlayerItem:nil]` at `application_player.mm:799` in
  `shutdownPlayer`.

Verdict: VERIFIED that the edge case exists and exposes the old position through the timebase.
It is only reachable with an explicit cancel, which Cobalt does not issue today; a network
failure gives no completion instead. Of the options in section 11:
- "Clear pending only on `finished=YES`" would keep GetInfo at 300 while playback moves on
  from 300.
- "Accept the timebase" gives the backward jump.
The data favours the optional amendment in 6.1 (hold the target until the timebase reaches it),
which covers this case too. Owner decision.

## Item 7: other items from sections 11 and 13

- Negative timebase at start: VERIFIED again. 2 samples at start in each of 4 logs with `tb`,
  -7.5 to -15.8 ms while `ct=0` (for example `PROBE getinfo tb_t=-0.0138121 tb_rate=1 ct=0`,
  `verify-tb-single.log`). The poller saw -38 to -40 ms at the moment the rate became 1. The
  clamp at 0 is needed.
- `currentTime` during a long in-flight seek returns the target without blocking (item 5). The
  blocks come from rate changes and seek starts and ends, not from the seek's length.
- Out of scope, still UNVERIFIED:
  - device behaviour of all of the above;
  - FairPlay streams;
  - live streams and changing date mappings (step 2 option A);
  - `start_date` jitter (option A);
  - consumers of `start_date` in `cobalt/internal/` or `third_party/internal/`;
  - the REPORT D18 40 ms device gap;
  - the post-seek dip on device.

## Probes

Added in `starboard/tvos/shared/media/application_player.mm`. All are log-only and gated by
`ABH_PROBE`; the changes are in `probe/apply_verify_probes.py`.
- `first0`: first-read timing of `status`, `currentItem.status`, `duration`,
  `timeControlStatus`, `rate`, `volume`, then `currentTime`, at the start of `abhProbeGetInfo`.
- `tb` (extended): `PROBE tbonly` timing of `CMTimebaseGetTime` and `CMTimebaseGetRate`.
- `ratelag`: timebase read right after the rate setter in `-setPlaybackRate:`.
- `ctpoll` / `tbpoll`: background poller. It adds the ivar `_abhPollTimer`, is created in
  `assetTracksLoadedForAsset:` and is cancelled in `removePlayerNotifications`.

Added and then removed:
- `cancelseek`: an action probe in `-setCurrentMediaTime:` that called `cancelPendingSeeks`.
  It was reverted after the item 6 runs, and the app was rebuilt without it.
  `grep -c cancelPendingSeeks application_player.mm` returns 0.

Outside the repo (scratchpad, copied to `probe/`):
- the `pauseplay`, `pausedseek` and `seekonly` cases in `probe.html`;
- `fail_proxy.py`.

Patches:
- `seek-tracing-logs.patch` was regenerated with `git diff`.
- `getinfo-fix/getinfo-probes-only.patch` was regenerated against the pre-probe copies.
  Reverse-applying it with `patch -R -p5` on copies of the three files gives files
  byte-identical to the pre-probe versions.

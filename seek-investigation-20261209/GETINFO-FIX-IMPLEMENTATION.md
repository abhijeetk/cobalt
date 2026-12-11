# Implementation: non-blocking SbPlayerGetInfo in the tvOS URL player

- Date: 2026-12-10. tvOS simulator only (Apple TV 4K 3rd gen,
  `011B3A91-D628-43E8-969E-671832900A4B`, `out/tvos-arm64-simulator_qa`).
- Design reference: `GETINFO-FIX-ARCHITECTURE.md` sections 6.1, 6.2 and 6.3
  (option B). Not implemented, as decided: the "hold the target until the
  timebase reaches it" amendment, option A for `start_date`, and anything from
  PR 14549.
- Logs: `runs/impl-*.log`. Scripts: `impl/` (`run_nplb.sh`, `measure.sh`,
  `analyze.py`, `analyze_probe.py`) and the per-commit patches
  `impl/c{1,2,3}-app.patch` against the previous commit.

## 1. Branch and commits

Branch `tvos-url-player-nonblocking-getinfo`, created from `main_dec_9` at
`ae64fb7e1b852` in this checkout. Local only, nothing pushed.

| # | Hash | Subject | Files (+/-) |
|---|---|---|---|
| C1 | `28149efc15095` | tvos: Report URL player media time without blocking | `application_player.mm` +50/-7, `url_player_create_test.cc` +23/-0 |
| C2 | `70d09ec4a8f57` | tvos: Do not report a dropped URL player seek as the media time | `application_player.mm` +12/-0, `url_player_create_test.cc` +15/-0 |
| C3 | `b9a23c744fa20` | tvos: Do not read the URL player date in SbPlayerGetInfo() | `application_player.mm` +4/-1, `url_player_create_test.cc` +46/-0 |

What each commit changes in `starboard/tvos/shared/media/application_player.mm`:

- C1: ivars `_seekTime`, `_seekTicket`, `_seekPending`, protected by
  `@synchronized(self)`. `-seekTo:ticket:` sets them before it dispatches to
  main. `-currentMediaTime` returns `_seekTime` while pending, otherwise
  `CMTimebaseGetTime(item.timebase)` converted with
  `CMTimeConvertScale(..., 1000000, kCMTimeRoundingMethod_QuickTime)` and
  clamped with `std::max(mediaTime, 0ll)`, as `AVSBSynchronizer` does. The item
  is held in a strong local while its timebase is read (the file has no
  `CFRetain` pattern; the item owns the timebase). `-setCurrentMediaTime:`
  captures `_ticket` before `seekToTime:`, and the completion clears pending
  only if `_seekTicket` still matches. Returns 0 when there is no timebase.
- C2: both dropped-seek early returns (not initialized, in the `seekTo` block;
  not ready, in `-setCurrentMediaTime:`) clear pending only if `_seekTicket`
  still belongs to the dropped seek (`== ticket` and `== _ticket`).
- C3: `-currentDate` returns 0, so `start_date` is 0.

Each commit was staged with `git apply --cached` from a patch built against
the committed state. `git diff --cached` and `git show --format= <commit>`
contain no `ABHIJEET`, `PROBE`, `ABH_` or `TEMP` (0 matches for each commit).
The pre-commit hooks (clang-format, cpplint and others) passed for all three.
`ninja -C out/tvos-arm64-simulator_qa cobalt nplb -j14` succeeded before each
commit. The working tree still carries the original tracing and probes,
uncommitted: `git diff --stat` shows the same 10 files and 449 insertions as
before.

## 2. Tests

Run with `impl/run_nplb.sh <name> 'SbUrlPlayer*:SbPlayerUrlTest*'`, which
installs `nplb.app` (bundle `org.chromium.ost.chrome.unittests.dev`) and runs
`xcrun simctl launch --console-pty ... --gtest_filter=...`. On tvOS the tests
run on the main thread; `RunTestBlockingAction()` runs work on a background
thread while it pumps the main loop.

### C1: `SbUrlPlayerPrepareTest.GetInfoReportsSeekTargetOnceSeekIsIssued`

After Initialized, `SbPlayerSeek(player_, 1'250'000, 1)`, then
`SbPlayerGetInfo()` at once: expects exactly 1,250,000. After Presenting:
expects within 25 ms of it.

- Before the fix (`runs/impl-nplb-baseline-tests-only.log`):
  `Expected equality of these values: info.current_media_timestamp Which is: 33366 kSeekTarget Which is: 1250000`.
  At HEAD the seek is still queued for main when SbPlayerSeek() returns, so
  `currentTime` reads the old position.
- After the fix: passed in 4 of 4 full runs (`impl-nplb-c1-run{1..4}.log`,
  8 of 8 tests each), then in every later run.

### C2: `SbUrlPlayerPrepareTest.GetInfoIgnoresSeekBeforeInitialized`

`SbPlayerSeek(player_, 1'250'000, 1)` right after creation, then after
Initialized `SbPlayerGetInfo()` must report less than the target (the paused
player stays at the start).

- At HEAD this passes (the dropped seek leaves no state). With C1 and without
  C2 it fails (`impl-nplb-c2-test-before-fix.log`):
  `Expected: (info.current_media_timestamp) < (kSeekTarget), actual: 1250000 vs 1250000`.
- After C2: 3 of 3 runs, 9 of 9 tests (`impl-nplb-c2-run{1..3}.log`).
- The second drop path (not ready to play) is not reachable from nplb and has
  no test.

### C3: `SbUrlPlayerPrepareTest.GetInfoDoesNotBlockOnRateChangeOrSeek`

`GetLongestGetInfoFor(300 ms)` calls `SbPlayerGetInfo()` every 5 ms on a
background thread (as StarboardRenderer does) while the main loop runs, and
returns the longest call. The test checks it stays under 10 ms after
`SbPlayerSetPlaybackRate(1)`, after a seek while playing, and after
`SbPlayerSetPlaybackRate(0)`.

This test was first written for C1, but it cannot pass with C1 alone. At HEAD
the first run showed the block after rate 0 entirely in the date read:
`SbPlayerGetInfo SLOW total_us=36670 currentTime_us=42 ... frames+date_us=36626`.
So it went into C3, the commit after which GetInfo is expected not to block.
The measured values below come from a temporary `[ABHIJEET][IMPL]` log in the
helper, which was never committed and is removed from the working tree.

| State | Runs | Longest call after rate 1 / seek / rate 0 (us) | Result |
|---|---|---|---|
| HEAD (tests only) | 1 | 1,273 / 28 / 36,714 | FAIL |
| C1 + C2 (before C3) | 3 | 1,325 / 20 / 34,217; 1,210 / 28 / 29,565; 1,141 / 43 / 36,881 | FAIL 3 of 3, all at rate 0 |
| C1 + C2 + C3 | 5 | 8 / 9 / 5; 5 / 9 / 5; 5 / 10 / 4; 9 / 14 / 4; 5 / 10 / 5 | PASS 5 of 5 |

Failure output before C3 (`impl-nplb-c3-test-before-fix-1.log`):
`Expected: (GetLongestGetInfoFor(kGetInfoPollTime)) < (kGetInfoBudget), actual: 34217 vs 10000 after the playback rate was set to 0.`

The seek in this test never blocked (20 to 43 us, local file). The test
therefore relies on the rate 0 block to catch a regression. With C3 the
margin is about 700 times (max 14 us against 10 ms), so I do not expect it to
be flaky on the simulator. It has not been run on a device.

Flakiness check: all `SbUrlPlayer*` and `SbPlayerUrlTest*` tests passed in
every run after each fix: C1 4 runs, C2 3 runs, C3 5 runs, plus a final run on
the rebuilt tree (`impl-nplb-final.log`, 10 of 10). No test failed
intermittently.

## 3. Measurements

Configurations (all with the working-tree tracing, probes inactive):

- `baseline`: HEAD code. The working-tree file was temporarily replaced by a
  reconstructed copy of the original working tree (tracing only; diff against
  HEAD is 353 insertions and 0 deletions, as before), built, measured, then
  swapped back.
- `phase1`: C1 + C2. `phase2`: C1 + C2 + C3.
- `*-noct`: the same three, with the tracing macro `ABH_CT` changed to always
  return -1, so the tracing never reads `AVPlayer.currentTime` off main. See
  section 4 for why. Temporary and reverted; the working tree has the original
  macro again.

Runs per configuration: `case=single&runs=3`, `case=double&runs=3`,
`case=triple&runs=3`, each launched 3 times (9 logs, 27 page runs), plus
`probe.html?case=destroy` and `probe.html?case=pauseplay` once each. Logs:
`runs/impl-<config>-<case>-<n>.log`, `runs/impl-<config>-destroy.log`,
`runs/impl-<config>-pauseplay.log`. Counted with `impl/analyze.py <config>`
and `impl/analyze_probe.py <config>`.

How each number is counted:

- SLOW: `SbPlayerGetInfo SLOW` lines (calls over 3 ms). A field counts if it
  is over 1 ms in that line. The field `currentTime_us` times
  `-currentMediaTime`, whatever it reads; `frames+date_us` contains the
  `currentDate` read.
- Startup delay: the first `updatePlayerState state=2 ticket=3` to the next
  `StarboardRenderer::OnBufferingStateChange (posted task runs) state=1`, one
  per log.
- After-seek delay: every later `updatePlayerState state=2` to the next posted
  state=1 task, if one comes before the next state=2.
- frozenReadyMs and PASS/FAIL: the page's `Run N:` console lines.
- CLAMPED: `PipelineImpl::GetMediaTime CLAMPED` lines; size is last - actual.
- Seek latency: `since_issue_us` of `seekToTime completion finished=1` with a
  non-zero target.

Values are min / median / max.

| Metric | baseline | phase1 | phase2 |
|---|---|---|---|
| SLOW lines (9 logs) | 64 | 119 | 0 |
| of which media time > 1 ms, max | 64, 59.7 ms | 0 | 0 |
| of which date > 1 ms, max | 52, 34.4 ms | 119, 68.8 ms | 0 |
| Startup delay (ms) | 1.1 / 17.2 / 66.9 | 1.0 / 37.5 / 69.4 | 19.3 / 31.3 / 46.4 |
| After-seek delay (ms) | 0.2 / 0.7 / 4.6 | 0.2 / 0.8 / 24.2 | 0.2 / 0.5 / 4.2 |
| Page result | PASS 27 / 27 | PASS 27 / 27 | PASS 27 / 27 |
| frozenReadyMs | 102 / 212 / 272 | 112 / 160 / 217 | 151 / 159 / 202 |
| CLAMPED lines, max | 0 | 15, 14.2 ms | 9, 23.0 ms |
| Seek latency (ms) | 22.9 / 98.7 / 148.7 | 22.8 / 98.1 / 150.4 | 26.6 / 107.8 / 150.0 |

Without the off-main `currentTime` read in the tracing:

| Metric | baseline-noct | phase1-noct | phase2-noct |
|---|---|---|---|
| SLOW lines | 63 (media time 61, max 69.2 ms; date 56, max 35.8 ms) | 118 (all date, max 71.1 ms) | 0 |
| Startup delay (ms) | 0.6 / 27.3 / 31.7 | 7.1 / 21.2 / 68.7 | 0.5 / 0.7 / 2.4 |
| After-seek delay (ms) | 0.2 / 0.6 / 4.7 | 0.2 / 0.7 / 7.7 | 0.2 / 0.4 / 2.3 |
| Page result | PASS 27 / 27 | PASS 27 / 27 | PASS 27 / 27 |
| frozenReadyMs | 205 / 211 / 261 | 152 / 157 / 207 | 151 / 156 / 214 |
| CLAMPED lines, max | 0 | 22, 21.3 ms | 13, 46.9 ms |
| Seek latency (ms) | 26.1 / 100.5 / 152.4 | 24.5 / 100.7 / 151.7 | 27.1 / 101.9 / 141.3 |

The primary metric is the startup delay in the `-noct` table: 27.3 ms median
(max 31.7) at baseline, 21.2 ms (max 68.7) after Phase 1, 0.7 ms (max 2.4)
after Phase 2. All runs were in the fast regime (seek median about 100 ms).

Probes:

| | baseline | phase1 | phase2 | baseline-noct | phase1-noct | phase2-noct |
|---|---|---|---|---|---|---|
| destroy: SLOW lines between the last seek and `destroy` (sum) | 1 (63.5 ms) | 2 (47.5 ms) | 0 | 1 (57.8 ms) | 2 (63.6 ms) | 0 |
| destroy: last seek to `destroy` on main | 65.7 ms | 49.8 ms | 47.1 ms | 60.3 ms | 67.9 ms | 60.3 ms |
| pauseplay: SLOW lines, max | 2, 27.1 ms | 3, 31.6 ms | 0 | 1, 14.3 ms | 2, 12.9 ms | 0 |
| pauseplay: overshoot after each of 3 pauses | 0 ms | 0 ms | 0 ms | 0 ms | 0 ms | 0 ms |
| pauseplay: final value reported after `setPlaybackRate 0` | 39 / 98 / 131 ms | 34 / 96 / 35 ms | 63 / 74 / 62 ms | 75 / 80 / 102 ms | 69 / 76 / 89 ms | 93 / 119 / 9 ms |

The seek-to-destroy time is not a measure of GetInfo blocking. In
`phase2-noct` the StarboardRenderer thread was idle from 2.5 ms after the seek
until `destroy`, and the page's own "destroying" console line already arrived
about 63 ms after its "seek to 100" line. The criterion that matters (run 5 in
architecture section 12, no SLOW line before `destroy`) is met in Phase 2.

## 4. What did not behave as the architecture document predicted

- Startup delay after Phase 2 with the normal tracing: 19.3 to 46.4 ms, not
  under 10 ms. The block moved to the tracing line at the top of
  `-setPlaybackRate:`, which evaluates `ABH_CT(_player)`. That macro reads
  `AVPlayer.currentTime` when not on main, and StarboardRenderer calls
  `SbPlayerSetPlaybackRate` right after it posts HAVE_ENOUGH. Example,
  `impl-phase2-single-1.log`: `SbPlayerBridge::SetPlaybackRate -> SbPlayer rate=1`
  at +0.16 ms, the `setPlaybackRate 1` tracing line at +43.3 ms, the posted
  HAVE_ENOUGH task at +43.5 ms. With `ABH_CT` returning -1 the delay is 0.5 to
  2.4 ms. So the remaining delay was a tracing artifact. The `nomainct` control
  in the earlier report removed only main-thread reads, so this off-main read
  was still in all earlier logs, including the baseline.
- Phase 1 alone does not improve the startup delay, and it doubles the SLOW
  line count (64 to 119). With `currentTime` gone, `currentDate` becomes the
  first blocking read and takes the whole block (up to 71.1 ms). Section 6.3
  predicted that Phase 1 alone would not make GetInfo non-blocking; it did not
  predict that the delay could get worse. Phase 1 is only useful together with
  Phase 2.
- frozenReadyMs went down by about 50 ms (median 211 to 212 ms at baseline,
  156 to 160 ms in every fixed configuration). Sections 1 and 3.3 expected no
  effect on the post-seek freeze. I did not find the cause. One plausible
  reason is that GetInfo now reports the target as soon as the seek is issued,
  and the timebase as soon as the seek completes, but I did not verify this.
- Post-seek dip larger than measured before: up to 46.9 ms below the target
  (`impl-phase2-noct-double-3.log`: the seek to 100 s completed with
  `finished=1`, and 67 ms later GetInfo returned 99.950 s). Section 11 expected
  6 to 23 ms, and CLAMPED lines of about 25 ms. `PipelineImpl` clamped every one
  of these lines (59 lines across the four fixed configurations, none at
  baseline), so the page never saw a value below the target, and all page runs
  passed. This dip is what the deferred "hold until reached" amendment would
  remove.
- The superseded-seek path worked as designed: in the same log the superseded
  seek to 300 s completed with `finished=0 ... start_ticket=13 cur_ticket=15`,
  and GetInfo kept reporting 100 s until seek 15 completed.
- The C3 nplb test cannot be a C1 test (see section 2): in the test, the seek
  did not block at all, and the rate 0 block landed in `currentDate`.
- In nplb at HEAD, GetInfo right after Initialized read 33,366 us, not 0.

## 5. Not verified

- Device. Nothing here ran on a device: not the nplb tests, not the page runs,
  not the timebase cost. The device build was not attempted.
- FairPlay streams, live streams, and the slow regime (400 to 600 ms blocks).
  All runs were in the fast regime.
- The "not ready to play" dropped-seek path (C2) has no test and was not
  reached in any run.
- The latest seek ending with `finished=NO` and no newer seek. Not triggered
  here (no `cancelPendingSeeks` in this code). With C1 GetInfo would report the
  old position for about 60 ms (verification item 6).
- `start_date` readers in `cobalt/internal/` and `third_party/internal/`. My
  attempt to search those untracked trees was denied by the tool permissions,
  so I did not search them. In the tracked tree, `SbPlayerBridge::GetStartDate()`
  still has no callers. The C3 comment says nothing reads `start_date` on tvOS,
  which holds only for the tracked tree.
- The cause of the frozenReadyMs improvement (section 4).
- The production cost of `@synchronized(self)` in `-currentMediaTime` under
  contention. No SLOW line and no nplb call over 14 us was seen.

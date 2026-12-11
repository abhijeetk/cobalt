# Device verification: non-blocking SbPlayerGetInfo in the tvOS URL player

- Date: 2026-12-10. Branch `tvos-url-player-nonblocking-getinfo` (C1 `28149efc15095`,
  C2 `70d09ec4a8f57`, C3 `b9a23c744fa20` on `ae64fb7e1b852`), with the uncommitted
  `[ABHIJEET][SEEK]` tracing and gated probes in the working tree.
- Device: Abhijeet-TVOS, Apple TV 4K (3rd generation), AppleTV14,1, tvOS 27.2.1
  (build 24K157), connected over WiFi (`98468415-691B-5FA2-8721-5AC9FCC31658`).
- Logs: `runs/device-<config>-<case>-<n>.log`, `runs/device-<config>-{destroy,pauseplay}.log`,
  `runs/device-nplb-fix-run{1,2,3}.log`. Scripts: `impl-device/`.
- Compared with the simulator report in `GETINFO-FIX-IMPLEMENTATION.md`.

## 1. Summary

- nplb: all 10 `SbUrlPlayer*` and `SbPlayerUrlTest*` tests passed in 3 of 3 runs on the
  device, including the 3 new tests.
- With the fix there was no `SbPlayerGetInfo SLOW` line in any device log (0 in 63 page
  logs and 4 probe logs). At baseline there were 210 to 229 per configuration, up to
  311 ms. On the device every one of them was the `currentDate` read; the `currentTime`
  read never took more than 0.35 ms.
- REPORT issue 6 is real on the device and the fix removes it. While a seek is in
  flight, `AVPlayer.currentTime` and the item timebase both keep reporting the pre-seek
  position for up to 390 ms, and in slow seeks for several seconds. At baseline,
  GetMediaTime reported the pre-seek position in 1,160 of 1,165 in-flight samples, and the
  page failed every double and triple run (36 of 36) with "30 samples too high": after
  `seeked` it saw 501 s instead of 100 s. With the fix, GetMediaTime reported the seek
  target in 2,334 of 2,334 in-flight samples, and no page run failed that way.
- The device ran in two network regimes. In the first fix run, AVPlayer seeks took a
  median of 359 ms (max 1.2 s) and all 27 page runs passed. Later, some seeks took 1 to
  9 s, and 41 of 72 fix-build double and triple runs failed with "frozen after seeked
  while ready". A control rebuild with the normal tracing failed in the same way, so
  this is not caused by disabling `ABH_CT`. The freeze tracks the AVPlayer seek time
  (section 6.3). It comes from the early HAVE_ENOUGH that the pipeline gets before
  AVPlayer finishes the seek, a pre-existing issue that the fix exposes as a freeze
  instead of a wrong position.
- Timebase cost on the device: `CMTimebaseGetTime` max 0.71 ms, and item plus timebase
  plus get under 1 ms in all 4,521 samples. `currentTime` in the same probe reached 3.5 ms.
- The post-seek dip is larger on the device: up to 121 ms below the target, compared
  with 46.9 ms on the simulator. `PipelineImpl` clamped all of it, so the page never saw
  a value below the target.

## 2. Build and deploy

I did not use `deploy_and_run_cobalt_device.sh`, because its entitlement check runs
`rm -rf ./deploy` and rewrites the user's `deploy/` folder. I ran the same `devicectl`
commands that `deploy-tvos.md` documents directly. `args.gn` was read and not changed.

- Build: `ninja -C out/tvos-arm64-device_qa cobalt nplb -j50 > <scratchpad>/impl-device/build-*.log 2>&1`.
  All builds succeeded: fix, fix-noct, fix again, baseline, baseline-noct, fix final.
- Signing: the build signs `cobalt.app` and `nplb.app` with "Apple Development: Abhijeet
  Kandalkar (SZ62YKBBA8)", team 6YQ46VM57R, an embedded profile and the
  `application-identifier` entitlement. The re-sign step in `deploy-tvos.md` was not needed.
- Both apps have the bundle ID `abhijeet.tvos.org.chromium.chrome.unittests.dev`, so each
  install replaces the other. I ran nplb first, then the page runs.
- Install: `xcrun devicectl device install app --device <UUID> out/tvos-arm64-device_qa/<app>.app`.
- nplb: `xcrun devicectl device process launch --device <UUID> --console --terminate-existing <bundle> --gtest_filter='SbUrlPlayer*:SbPlayerUrlTest*'`
  (`impl-device/run_nplb_dev.sh`). The repo and deploy files have no nplb-on-device
  recipe; this is the documented launch command with a gtest argument.
- Page runs: the same launch with the page URL as the argument (`impl-device/run_dev.sh`,
  `impl-device/measure_dev.sh`). The app is stopped once the page prints `Summary:`.
- Probe environment: `--environment-variables '{"ABH_PROBE":"tb"}'` on the launch. This
  is a standard `devicectl` option that the user's deploy files do not use. The log
  confirms the variable arrived (`ENV={"ABH_PROBE":"tb"}`, and 2,149 to 2,372
  `PROBE getinfo` lines per configuration).
- Serving: the existing servers on 8080 and 8090 are bound to 127.0.0.1. I started two
  extra `python3 -m http.server` instances bound to the LAN address only
  (`192.168.1.6:18080` for `Desktop/upstream-v1/test-pages/hls-urlplayer`, and `:18090`
  for `scratchpad/probe`), then stopped them. The page URL was
  `http://192.168.1.6:18080/hls-seek-ticket-test.html?src=http://192.168.1.6:18080/streams/x36xhzz/x36xhzz.m3u8&case=<case>&runs=3`.
  The app has `NSAllowsArbitraryLoads=true`.
- Network: WiFi, ping from the Mac to the Apple TV 4 to 107 ms (average 14 to 24 ms).

### Baseline build

The command from the plan,
`git diff ae64fb7e1b852 HEAD -- application_player.mm url_player_create_test.cc | git apply -R`,
does not apply on top of the tracing (`patch failed: application_player.mm:16`, still
failing with `-C1` and `-C0`), because the tracing lines sit inside the fix hunks.

What I did instead, without checkout, stash or reset:

- `url_player_create_test.cc`: `git apply -R` of its part of the diff. It applied cleanly.
- `application_player.mm`: a 3-way `git merge-file` on scratch copies, taking the
  working-tree file and replacing its HEAD content with the `ae64fb7e1b852` content.
  This gave 3 conflicts, all where fix lines and tracing lines are adjacent. I resolved
  them by keeping only the tracing and probe lines. The result differs from
  `ae64fb7e1b852` by 352 added lines and 0 removed lines, and contains no `_seekTime`,
  `_seekTicket` or `_seekPending`. I copied it over the working-tree file for the build.
- Restore: I copied back the saved working-tree file and ran `git apply` of the test diff.
  Afterwards `git diff HEAD` was byte-identical to the diff saved before the baseline
  (`cmp` equal): the same 10 files, 449 insertions, 1 deletion, tracing and probes only,
  and no fix-reversal hunks. The final build in `out/tvos-arm64-device_qa` is the fix.

### No-ABH_CT builds

As on the simulator, the `ABH_CT` macro was temporarily changed to `(-1.0)`, so the
tracing never reads `AVPlayer.currentTime` off main. This was done for both the fix and
the baseline. Each time, the original line was restored with `sed` and checked against
the saved diff.

## 3. nplb on the device (fix build)

| Run | Tests | Result | Log |
|---|---|---|---|
| 1 | 10 | PASSED 10 | `runs/device-nplb-fix-run1.log` |
| 2 | 10 | PASSED 10 | `runs/device-nplb-fix-run2.log` |
| 3 | 10 | PASSED 10 | `runs/device-nplb-fix-run3.log` |

New tests, all 3 runs:

- `GetInfoReportsSeekTargetOnceSeekIsIssued`: OK, 59 ms in run 1.
- `GetInfoIgnoresSeekBeforeInitialized`: OK.
- `GetInfoDoesNotBlockOnRateChangeOrSeek`: OK, 946 ms in run 1. It uses a 10 ms budget.
  The per-call maxima are not printed, because the helper log used on the simulator was
  never committed, so the margin on the device is not known. It is at least under 10 ms
  in every phase.

The `ERROR: Failed to load the asset tracks` line in each log belongs to
`PrepareFailureIsReportedWithoutInitialized`, which expects that error.

I did not run nplb at baseline. The new tests are removed by the reversal, and the older
tests are not affected by the fix.

## 4. Page measurements: baseline vs fix

The metrics are counted as in the simulator report (`impl-device/analyze_dev.py`, the
same code as `impl/analyze.py` with the `device-` prefix). Values are min / median / max
over all cases. Each configuration has 9 logs and 27 page runs. The `fixr`, `fixr2` and
`fixnoctr` repeats have 6 logs each (double and triple only).

### With the normal tracing

| Metric | baseline | fix (first run) | fix repeat (`fixr` + `fixr2`) |
|---|---|---|---|
| SLOW lines | 217 | 0 | 0 |
| of which media time over 1 ms | 0 (max 0.35 ms) | 0 | 0 |
| of which date over 1 ms, max | 217, 311.1 ms | 0 | 0 |
| Startup delay (ms) | 0.8 / 0.9 / 1.9 | 0.5 / 0.9 / 5.8 | 0.5 / 0.5 / 1.2 |
| After-seek delay (ms) | 0.5 / 2.4 / 13.0 | 0.3 / 0.8 / 6.8 | 0.3 / 0.8 / 3.6 |
| Page result | PASS 9 / 27 (single 9, double 0, triple 0) | PASS 27 / 27 | PASS 17 / 36 |
| Failure kind | 18 of 18: "30 samples too high" | none | 19 of 19: "frozen after seeked while ready" |
| frozenReadyMs | 101 / 107 / 521 | 213 / 629 / 778 | 410 / 1,048 / 6,864 |
| CLAMPED lines, max | 2,031, 401,601 ms | 133, 116.5 ms | 159, 105.2 ms |
| Seek latency (ms) | 150 / 454 / 4,728 | 221 / 359 / 1,171 | 176 / 400 / 6,396 |
| In-flight GetMediaTime at target | 2 of 441 | 250 of 250 | 745 of 745 |
| Post-seek dip, max | none | 120.0 ms | 121.0 ms |

### Without the off-main `currentTime` read (`ABH_CT` returns -1)

| Metric | baseline-noct | fix-noct | fix-noct repeat |
|---|---|---|---|
| SLOW lines | 210, all date, max 207.0 ms | 0 | 0 |
| Startup delay (ms) | 0.8 / 1.1 / 4.2 | 0.3 / 0.7 / 1.7 | 0.5 / 0.5 / 0.8 |
| After-seek delay (ms) | 0.6 / 2.7 / 11.1 | 0.3 / 0.8 / 3.5 | 0.4 / 0.8 / 3.3 |
| Page result | PASS 9 / 27 (single 9, double 0, triple 0) | PASS 14 / 27 (single 9, double 3, triple 2) | PASS 9 / 18 |
| Failure kind | 18 of 18: "30 samples too high" | 13 of 13: frozen | 9 of 9: frozen |
| frozenReadyMs | 101 / 106 / 263 | 106 / 731 / 8,035 | 459 / 781 / 7,413 |
| CLAMPED lines, max | 2,129, 401,625 ms | 100, 115.1 ms | 89, 105.1 ms |
| Seek latency (ms) | 234 / 341 / 4,518 | 179 / 430 / 9,286 | 153 / 400 / 6,835 |
| In-flight GetMediaTime at target | 2 of 396 | 651 of 651 | 530 of 530 |
| Post-seek dip, max | none | 123.7 ms | 118.3 ms |

Notes on reading the tables:

- At baseline, the low frozenReadyMs and the huge CLAMPED values come from the same bug.
  The page saw time running from the pre-seek position (about 500 s) instead of the
  target (100 s), so nothing looked frozen. `PipelineImpl` clamped the true position
  against the stale "last" value, so `last - actual` was about 400 s.
- The order of the runs was: fix, fixtb, fix-noct, fix-noct repeat, fix repeat 1,
  baseline, baseline-tb, baseline-noct, fix repeat 2. The baseline ran in the slow
  regime (seek max 4.7 s), between two fix repeats that also had slow seeks. Its
  failures do not depend on the regime: all 36 baseline double and triple runs failed
  with the wrong position, including runs whose seeks took under 400 ms.

### Probes

| | baseline | fix | baseline-noct | fix-noct |
|---|---|---|---|---|
| destroy: SLOW lines between the last seek and `destroy` (sum) | 5 (84.7 ms) | 0 | 1 (71.6 ms) | 0 |
| destroy: last seek to `destroy` on main | 1,929.8 ms | 117.3 ms | 83.5 ms | 84.6 ms |
| pauseplay: SLOW lines, max | 6, 39.8 ms | 0 | 11, 10.0 ms | 0 |
| pauseplay: overshoot after each of 3 pauses | 0 ms | 0 ms | 0 ms | 0 ms |
| pauseplay: final value reported after `setPlaybackRate 0` | 60 / 76 / 90 ms | 63 / 81 / 82 ms | 55 / 59 / 60 ms | 72 / 83 / 101 ms |

Architecture run 5 (no SLOW line before `destroy`) and run 12 (stop within one 125 ms
tick, no overshoot) both pass with the fix on the device.

## 5. Comparison with the simulator

| Metric | Simulator baseline-noct | Simulator phase2-noct | Device baseline-noct | Device fix-noct |
|---|---|---|---|---|
| SLOW lines | 63 (media time 61, max 69.2 ms; date 56, max 35.8 ms) | 0 | 210 (all date, max 207 ms) | 0 |
| Startup delay median (ms) | 27.3 | 0.7 | 1.1 | 0.7 |
| After-seek delay max (ms) | 4.7 | 2.3 | 11.1 | 3.5 |
| Page PASS | 27 / 27 | 27 / 27 | 9 / 27 | 14 / 27 (27 / 27 with normal tracing in the fast regime) |
| frozenReadyMs median | 211 | 156 | 106 (time not frozen, wrong position) | 731 |
| CLAMPED max | 0 | 46.9 ms | 401,625 ms (stale position) | 115.1 ms |
| Seek latency median / max (ms) | 100 / 152 | 102 / 141 | 341 / 4,518 | 430 / 9,286 |

Differences:

- On the simulator the block was split between `currentTime` and `currentDate`. On the
  device only `currentDate` blocked, and the blocks were larger (p50 5.3 ms, p90 72 to
  79 ms, max 311 ms; 79 over 10 ms, 55 over 50 ms and 10 over 100 ms in the baseline
  logs). So on the device, C3 is the commit that removes the blocking, and C1 is the one
  that fixes the reported position.
- The startup delay was not a problem on the device at baseline (median about 1 ms),
  unlike the 27 ms on the simulator. The `ABH_CT` skew seen on the simulator does not show
  on the device: the fix with the normal tracing had a median startup delay of 0.9 ms.
- On the simulator the baseline page passed 27 of 27, because AVPlayer's `currentTime`
  moved to the target quickly. On the device the baseline fails every double and triple
  run, which is the original ticket bug. So the device is the better reproduction.
- AVPlayer seeks are 3 to 4 times slower on the device, over WiFi, with a long tail.
  This makes the post-seek dip larger (about 120 ms against 47 ms) and exposes the early
  HAVE_ENOUGH freeze.

## 6. Device-only findings

### 6.1 Issue 6: pre-seek position during a seek

Raw AVPlayer values, from the `tb` probe, which reads both values on each GetInfo call
while a seek is in flight:

- fix build (`device-fixtb-*`): timebase at the pre-seek position in 319 of 325 in-flight
  samples, at the target in 6, never anywhere else. `currentTime` gave exactly the same
  split. The last stale sample came 23 to 389 ms after the seek was issued.
- baseline (`device-basetb-*`): the same, 674 of 679 at the pre-seek position, with stale
  samples up to 6.2 s after the seek during slow seeks.

GetMediaTime, from `StarboardRenderer::GetMediaTime sb=` between the seek and its
`finished=1` completion (`impl-device/analyze_issue6.py`):

- baseline, all builds: 1,160 of 1,165 samples at the pre-seek position (baseline 439 of
  441, baseline-noct 394 of 396, baseline-tb 327 of 328); the other 5 were at the target.
- fix, all builds: 2,334 of 2,334 samples exactly at the seek target (fix 250, fix-noct
  651, the repeats 358, 387 and 530, fixtb 158).

So the answer to issue 6 is yes. Without the fix, GetMediaTime reports the pre-seek
position during a seek on the device, and the page sees it after an early `seeked`.
C1's `_seekTime` while a seek is pending prevents it.

### 6.2 Timebase cost on the device

From the `tb` probe, 2,149 samples on the fix build and 2,372 on the baseline:

| Read | median | p99 | max | over 1 ms |
|---|---|---|---|---|
| `currentItem` | 1 to 3 us | 16 to 22 us | 845 us | 0 |
| `.timebase` | 1 to 2 us | 8 to 9 us | 298 us | 0 |
| `CMTimebaseGetTimeAndRate` | 2 us | 6 to 11 us | 231 us | 0 |
| `CMTimebaseGetTime` alone | 3 to 5 us | 19 us | 713 us | 0 |
| `AVPlayer.currentTime` (for comparison) | 35 to 68 us | 235 to 304 us | 3,518 us | 5 |

The timebase reads stay under 1 ms on the device, including during slow seeks.

### 6.3 Freeze after an early `seeked`

All 41 fix-build FAILs were "frozen N ms after seeked while ready". The page limit is
800 ms (`FREEZE_LIMIT_MS`). Example, `device-fixnoct-double-3.log` run 3:

- The seek to 100 s was issued at 14:49:57.312.
- `PipelineImpl::OnBufferingStateChange state=1` arrived 52 ms later, so the page got
  `seeked` with readyState 3.
- AVPlayer's `seekToTime` completion came 9,286 ms after the seek was issued.
- GetMediaTime stayed at exactly 100 s (C1's pending target) until then, and then
  advanced.

Over 99 fix-build double and triple runs, the page's frozenReadyMs minus the AVPlayer
time for the final seek to 100 s has a median of 247 ms. Every run whose final seek took
more than 800 ms failed, and none passed. Five FAIL runs had a final seek under 400 ms
(176, 318, 343, 367 and 382 ms, with freezes of 1.0 to 8.0 s). I did not explain those
five; the pairing of run and seek in my script may be wrong for them.

This is the early HAVE_ENOUGH (the relabelled-ticket issue in REPORT.md), not GetInfo.
At baseline the same early `seeked` shows up as a wrong, too-high position instead of a
freeze. The fix makes the reported time correct but cannot make it advance before
AVPlayer finishes the seek.

### 6.4 Block sizes at baseline

`SbPlayerGetInfo SLOW` totals, all in `frames+date_us`:

| Config | Lines | p50 | p90 | max | over 10 ms | over 50 ms | over 100 ms |
|---|---|---|---|---|---|---|---|
| baseline | 229 | 5.8 ms | 79.2 ms | 311.2 ms | 79 | 55 | 10 |
| baseline-noct | 224 | 5.3 ms | 71.7 ms | 207.0 ms | 81 | 52 | 4 |
| baseline-tb | 151 | 5.0 ms | 76.5 ms | 224.6 ms | 44 | 36 | 6 |

These counts include the destroy and pauseplay probes. The `currentTime_us` field never
exceeded 0.35 ms at baseline.

No 400 to 600 ms block was seen. The largest was 311 ms.

## 7. Still unverified

- FairPlay streams and live streams on the device (architecture run 14 asks for a
  FairPlay stream). Only the clear `x36xhzz` HLS stream was used.
- Stall (run 3), end of stream (run 4) and the date proxy (run 6, option A). These were
  not run on the device.
- The margin of `GetInfoDoesNotBlockOnRateChangeOrSeek` on the device: it passed, but the
  per-call maxima were not logged.
- The second dropped-seek path in C2 (not ready to play), and a latest seek that ends
  with `finished=NO`. Neither was reached.
- The early HAVE_ENOUGH freeze (section 6.3), and why 5 FAIL runs had short final seeks.
  These are out of scope for this fix but now visible on the device.
- The post-seek dip of up to 121 ms is clamped by `PipelineImpl`, and the page never saw
  it. Whether other consumers of GetMediaTime see it was not checked. This is what the
  deferred "hold until reached" amendment would address.
- `start_date` readers in `cobalt/internal/` and `third_party/internal/`. Not searched.
  The device build includes `cobalt/internal` (`is_internal_build = true`), and nothing
  failed with `start_date == 0` in these runs.
- The YouTube app on the device (REPORT D18). Not run.
- Whether the network regime affects the results: they span two regimes on one WiFi
  link. A wired or more stable link would give cleaner seek latencies.

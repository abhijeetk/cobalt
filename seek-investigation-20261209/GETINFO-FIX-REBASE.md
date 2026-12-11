# Rebase of the GetInfo fix onto PR 14549

- Date: 2026-12-10.
- New branch: `wip/issue-4-tvos-url-player-nonblocking-getinfo`, on `ae64fb7e1b852` (the same base as
  `tvos-url-player-nonblocking-getinfo`, which is unchanged at `b9a23c744fa20`).
- The main checkout is now on the new branch, with the `[ABHIJEET][SEEK]` tracing and
  `[ABHIJEET] PROBE` code still uncommitted in the same 10 files.
- Logs: `runs/wip-sim-*.log` and `runs/wip-device-*.log`.
- Scratch files (backup, patches, analysis scripts):
  `/private/tmp/claude-501/s/861199886679/scratchpad/rebase/`.

## 1. Branch and commits

`git log ae64fb7e1b852..wip/issue-4-tvos-url-player-nonblocking-getinfo`:

| Commit | Author | Subject | Refs trailer |
|---|---|---|---|
| `7d6796801b4fa` | Abhijeet Kandalkar <abhijeet@igalia.com> | tvos: Drop completions of superseded URL seeks | none (PR message unchanged, `Bug: 595132353`) |
| `b67c12d397842` | Abhijeet Kandalkar <abhijeet@igalia.com> | tvos: Report URL player media time without blocking | `seek-investigation-20261209/REPORT.md issue 4, seek-investigation-20261209/GETINFO-FIX-ARCHITECTURE.md` |
| `706b91b7be800` | Abhijeet Kandalkar <abhijeet@igalia.com> | tvos: Do not report a dropped URL player seek as the media time | `seek-investigation-20261209/REPORT.md issue 4, seek-investigation-20261209/GETINFO-FIX-ARCHITECTURE.md, seek-investigation-20261209/GETINFO-FIX-IMPLEMENTATION.md` |
| `d6c0ecd7cfd7a` | Abhijeet Kandalkar <abhijeet@igalia.com> | tvos: Do not read the URL player date in SbPlayerGetInfo() | `seek-investigation-20261209/REPORT.md issue 4, seek-investigation-20261209/GETINFO-FIX-ARCHITECTURE.md, seek-investigation-20261209/GETINFO-FIX-DEVICE.md` |

How the PR commit was obtained:

- `origin` in this repo has an empty fetch URL (its push URL is chromium.googlesource.com), so
  it does not point to youtube/cobalt. As instructed, I did not fetch and used the saved diff
  `pr14549/pr-now.diff` instead.
- I read the PR head commit's metadata read-only with `gh api repos/youtube/cobalt/commits/8f134125...`
  to keep its exact author, author date (2026-12-09T17:39:32Z) and message. Nothing was posted.
- `git apply` of the saved diff on `ae64fb7e1b852` applied cleanly. The resulting blobs are
  `8ea1750ec5a1` (test) and `932138c680b3` (`application_player.mm`), which are the post-image
  blob IDs in the PR diff, so the commit content equals the PR.
- The committer is the local user, so the commit hash differs from the PR's `8f134125`.

C1 to C3 were cherry-picked from `28149efc15095`, `70d09ec4a8f57` and `b9a23c744fa20`, keeping
their author, author date, subject and body, with one `Refs:` line added at the end. No
Co-Authored-By or Claude line. The documents are not in any commit.

Checks:

- Pre-commit hooks ran on all 4 commits (and again on the two `--amend` steps that added the
  trailer) and passed: clang-format, cpplint, whitespace, merge-conflict check, and others.
- `git diff ae64fb7e1b852 wip/...` touches only `application_player.mm` and
  `url_player_create_test.cc` (180 insertions, 13 deletions) and contains no `ABHIJEET` and no
  PROBE code.
- `git diff tvos-url-player-nonblocking-getinfo wip/...` is exactly the PR's change in its
  rebased form: the PR's nplb test, and the completion block moved into the PR's
  `dispatch_async` with the PR's ticket check. Nothing else differs.

## 2. Conflict resolution

C1 conflicted in both files. C2 and C3 applied cleanly.

`url_player_create_test.cc`: both tests were added after `SeekBeforeInitializedIsIgnored`. I kept
the PR's `BackToBackSeeksReportPresentingOnce` first and C1's
`GetInfoReportsSeekTargetOnceSeekIsIssued` after it, which is the commit order. C2 and C3 then
appended their tests after these, so the file order is: PR test, C1 test, C2 test, C3 test.
C1's new constants (`kSeekTarget`, `kSeekTolerance`) merged without conflict.

`application_player.mm`: git merged the `const int seekTicket = _ticket;` line itself (both sides
added the same line), so there is only one. The conflict was the completion handler. Final code
in `-setCurrentMediaTime:`:

```objc
  [self updatePlayerState:kSbPlayerStatePrerolling];
  const int seekTicket = _ticket;
  __weak SBDApplicationPlayer* weakSelf = self;
  [_player seekToTime:CMTimeMake(currentMediaTime, 1000000)
        toleranceBefore:kCMTimeZero
         toleranceAfter:kCMTimeZero
      completionHandler:^(BOOL finished) {
        // AVPlayer does not document this handler's queue; |_ticket| is
        // written on main.
        dispatch_async(dispatch_get_main_queue(), ^{
          SBDApplicationPlayer* strongSelf = weakSelf;
          if (!strongSelf) {
            return;
          }
          // A newer seek has replaced this one and reports its own completion.
          if (seekTicket != strongSelf->_ticket) {
            return;
          }
          @synchronized(strongSelf) {
            // Left set if a later seek is pending.
            if (strongSelf->_seekTicket == seekTicket) {
              strongSelf->_seekPending = false;
            }
          }
          [strongSelf updatePlayerState:kSbPlayerStatePresenting];
        });
      }];
```

The clear compares against `_seekTicket`, as architecture section 10 proposes.

## 3. Tracing re-merge

- Backup before switching: `rebase/tracing-before.patch` (`git diff HEAD`, 899 lines) and copies of
  the 10 modified files in `rebase/backup/`.
- The worktree was removed, then `git checkout -m wip/...`. 9 files carried over unchanged
  (byte-identical to the backup). `application_player.mm` had one conflict, in the completion
  handler, between the PR's `dispatch_async` block and the tracing log and probe that sat at the
  top of the old handler.
- Resolution: both tracing pieces now sit inside the `dispatch_async` block, in their original
  order: the `seekToTime completion finished=...` log right after `strongSelf` is taken, then the
  `[ABHIJEET] PROBE` main-thread read after the nil check, both before the PR's ticket check. So
  the log still prints for superseded seeks (the `finished=0` lines used in the analysis below).
  Every tracing line was kept and nothing else changed.
- Afterwards `git diff HEAD` has the same 10 files, 449 insertions and 1 deletion, as before. It
  has no conflict markers and no fix code. It is 901 lines against 899. The difference is only
  diff layout in `application_player.mm`: the completion hunk is split in two because the PR's
  ticket check sits between the tracing additions, which adds one hunk header and one context line.
  The other hunks only moved down by 8 lines.
- Effect on the tracing: the completion log now runs on main after the `dispatch_async` hop, so
  `since_issue_us` includes that hop and `cur_ticket` is read on main. This shifts the seek latency
  numbers by the queue delay, which was small in the logs (the same main thread already ran the
  completion before, `main=1` in all earlier lines).
- Mistake and fix: while checking the result I ran `git add -N .`, which marked all 306 untracked
  paths as intent-to-add in the index. I removed those index entries with `git rm --cached` on
  exactly that list. The files were never touched, and `git status` shows the same 45 untracked
  entries as before and only the 10 modified tracked files.

## 4. Simulator results

Build: `ninja -C out/tvos-arm64-simulator_qa cobalt nplb -j14`, succeeded
(`rebase/build-sim.log`).

### nplb

`impl/run_nplb.sh` with `SbUrlPlayer*:SbPlayerUrlTest*`, 3 runs: PASSED 11 of 11 each time
(`runs/wip-sim-nplb-run{1,2,3}.log`). The 11 tests include the PR's
`BackToBackSeeksReportPresentingOnce` and our 3 tests. In every run, the tracing inside the PR's
test shows the path it is meant to test: seek 2 completes with `finished=0 start_ticket=2
cur_ticket=3`, no Presenting follows it, and ticket 3 gets exactly one Presenting.

### Page cases (normal tracing)

Compared with `impl-phase2-*` (C1 + C2 + C3 without the PR, normal tracing). Values are
min / median / max. Each column has 9 logs, 27 page runs.

| Metric | phase2 | wip (PR + C1 to C3) |
|---|---|---|
| SbPlayerGetInfo SLOW lines | 0 | 0 |
| Page result | PASS 27 / 27 | PASS 27 / 27 |
| Startup delay (ms) | 19.3 / 31.3 / 46.4 | 2.5 / 12.3 / 39.0 |
| After-seek delay max (ms), single / double / triple | 1.1 / 4.0 / 4.2 | 4.3 / 6.1 / 5.1 |
| frozenReadyMs median, single / double / triple | 160 / 160 / 154 | 159 / 106 / 106 |
| CLAMPED lines, max | 9, 23.0 ms | 21, 43.0 ms |
| Seek latency median (ms), single / double / triple | 113 / 76 / 72 | 98 / 70 / 66 |
| In-flight GetMediaTime at target | not countable (older log format) | 109 of 109 |
| Post-seek dip, max | 46.9 ms (phase2-noct) | 51.0 ms |
| Relabelled Presenting after `finished=0` (double / triple) | 9 of 9 / 18 of 18 | 0 of 9 / 0 of 18 |
| Tickets with more than one Presenting (double / triple) | 9 / 9 | 0 / 0 |

Probes: destroy, 0 SLOW lines between the last seek and `destroy` (seek to destroy 46.8 ms,
phase2 47.1 ms). Pauseplay, 0 SLOW lines, 0 ms overshoot after each pause, final value reported
63 / 72 / 81 ms after `setPlaybackRate 0` (phase2 63 / 74 / 62 ms).

The startup delay with the normal tracing is still the `ABH_CT` off-main read described in
implementation section 4. It is not a regression. The relabelled and duplicate Presenting
counts come from `rebase/analyze_issue3.py`.

## 5. Device results

Device: Abhijeet-TVOS, `available (paired)` before the build and before each run. No "System is
asleep" message. Build: `ninja -C out/tvos-arm64-device_qa cobalt nplb -j50`, succeeded
(`rebase/build-device.log`; it recompiled `application_player.mm` and `url_player_create_test.cc`
and relinked both apps). `deploy_and_run_cobalt_device.sh` was not used.

Servers: `python3 -m http.server` on `192.168.1.6:18080` (`Desktop/upstream-v1/test-pages/hls-urlplayer`)
and `192.168.1.6:18090` (`scratchpad/probe`), started for the page runs and stopped afterwards.
Ping to the Apple TV: 6 to 58 ms, average 17 ms.

### nplb

`impl-device/run_nplb_dev.sh`, 3 runs: PASSED 11 of 11 each time
(`runs/wip-device-nplb-run{1,2,3}.log`). The PR's test passed with the same event sequence as on
the simulator (seek 2 `finished=0`, one Presenting for ticket 3). 0 SLOW lines in the nplb logs.

### Page cases (normal tracing)

Compared with the fix runs in `GETINFO-FIX-DEVICE.md` section 4 (same tracing, no PR).

| Metric | fix (first run) | fix repeat (`fixr` + `fixr2`, double and triple only) | wip |
|---|---|---|---|
| SLOW lines | 0 | 0 | 0 |
| Page result | PASS 27 / 27 | PASS 17 / 36 | PASS 24 / 27 (single 9, double 7, triple 8) |
| Failure kind | none | 19 of 19: frozen after seeked while ready | 3 of 3: frozen after seeked while ready |
| Startup delay (ms) | 0.5 / 0.9 / 5.8 | 0.5 / 0.5 / 1.2 | 0.5 / 0.9 / 3.1 |
| After-seek delay (ms) | 0.3 / 0.8 / 6.8 | 0.3 / 0.8 / 3.6 | 0.3 / 0.8 / 1.2 |
| frozenReadyMs median, single / double / triple | 629 overall | 1,048 overall | 261 / 261 / 359 |
| CLAMPED lines, max | 133, 116.5 ms | 159, 105.2 ms | 86, 155.3 ms |
| Seek latency (ms) | 221 / 359 / 1,171 | 176 / 400 / 6,396 | 217 / about 600 / 6,411 |
| In-flight GetMediaTime at target | 250 of 250 | 745 of 745 | 526 of 526 |
| Post-seek dip, max | 120.0 ms | 121.0 ms | 113.0 ms |
| Relabelled Presenting after `finished=0` (double / triple) | 9 of 9 / 18 of 18 | not counted | 0 of 10 / 0 of 18 |
| Tickets with more than one Presenting (double / triple) | 9 / 9 | not counted | 0 / 0 |

Seek latency medians per case for wip: single 338 ms, double 606 ms, triple 816 ms. Max 6.4 s.

Probes: destroy, 0 SLOW lines between the last seek and `destroy`, seek to destroy 114.1 ms
(fix 117.3 ms). Pauseplay, 0 SLOW lines, 0 ms overshoot, final value reported 60 / 77 / 82 ms
after `setPlaybackRate 0` (fix 63 / 81 / 82 ms).

### Network regime

This run was in the slow regime, like the fix repeats: AVPlayer seek latency up to 6.4 s, and 10
final seeks to 100 s took over 800 ms (971 ms to 6,410 ms). In the fix repeats, every run whose
final seek took over 800 ms failed with the freeze. Here all 10 of them passed. This is the
effect expected from the PR (REPORT issue 3): the page now gets `seeked` only after AVPlayer
finishes the seek, so the time no longer sits at the target while the page thinks it can play.

### The 3 failures

All three are "frozen N ms after seeked while ready", but not the early-HAVE_ENOUGH kind. The
final seek finished quickly, and AVPlayer then did not advance for over a second after the
completion and the rate change to 1 (`rebase/start_lag.py`, final seek to 100 s, AVPlayer seek
ms / ms from completion until GetMediaTime leaves 100 s):

| Log, run | Seek (ms) | Start lag (ms) | Page |
|---|---|---|---|
| `wip-device-double-2.log` run 1 | 255 | 1,364 | FAIL, frozen 1,409 ms |
| `wip-device-double-2.log` run 2 | 264 | 2,349 | FAIL, frozen 2,369 ms |
| `wip-device-triple-1.log` run 1 | 216 | 1,053 | FAIL, frozen 1,137 ms |
| all other 15 double and triple runs | 302 to 6,410 | 138 to 441 | PASS |
| fix first run, 18 runs (for comparison) | 311 to 528 | 104 to 320 | PASS |

In `wip-device-double-2.log` run 1 the sequence is: completion `finished=1` for ticket 9, Presenting
accepted, HAVE_ENOUGH posted, `setPlaybackRate 1` with `avplayer_rate=1 avplayer_t=100`, page
`seeked` and `playing`, then GetMediaTime stays at exactly 100 s for 1.36 s and starts moving
(first value 99.976 s). The pipeline and the URL player wrapper behaved correctly. AVPlayer had
completed the seek but was not yet playing, likely waiting for data (100 s was inside the
buffered range reported just before, so the cause is not clear). These are probably the same
as the 5 unexplained short-seek failures in `GETINFO-FIX-DEVICE.md` section 6.3. They are not
caused by the GetInfo change or the PR: the wrapper reports Presenting on seek completion, not
when AVPlayer starts to play.

## 6. Key checks

- The PR's test passes: 6 of 6 runs (3 simulator, 3 device), one Presenting for the last seek.
- GetInfo reports the target during a seek: 109 of 109 in-flight samples on the simulator, 526
  of 526 on the device, 0 at the pre-seek position.
- 0 `SbPlayerGetInfo SLOW` lines in all wip logs (simulator and device, page, probe and nplb).
- No new failures compared with the previous fix runs: the simulator is 27 of 27 as before. On
  the device the 3 failures are a freeze with a short seek, which already occurred in the fix
  repeats (5 runs). The long-seek freezes are gone.
- The PR changes the double and triple results as expected: 0 relabelled Presenting reports
  (simulator 0 of 27, device 0 of 28, previously 27 of 27), 0 tickets with more than one
  Presenting, the simulator frozenReadyMs median for double and triple drops from about 155 ms
  to 106 ms, and on the device all 10 slow final seeks pass.

## 7. Unexpected

- `origin` has no fetch URL, so the PR was taken from the saved diff (verified by blob IDs).
- The tracing completion log moved behind the `dispatch_async` hop (section 3).
- On the device, the max CLAMPED value was 155.3 ms (single case), above the 116.5 ms seen in
  the fix runs. The post-seek dip measured from GetMediaTime was 113 ms max, so the larger clamp
  is probably a different sample pairing in `PipelineImpl`. Not investigated.
- On the device, one double run had a seek to 500 s superseded (`finished=0` after 1.5 s), so the
  double case had 10 `finished=0` completions instead of 9. With the PR it got no Presenting.
- The `git add -N` slip described in section 3, undone in the index only.

## 8. Still unverified

- The cause of the post-completion start lag on the device (section 5). It needs a
  `timeControlStatus` and `reasonForWaitingToPlay` trace around the completion.
- A latest seek that ends with `finished=NO`. The PR reports Presenting for it anyway (it does
  not check `finished`), and C1 clears the pending target. Not reached in any run.
- The second dropped-seek path in C2 (not ready to play). Not reached.
- The `-noct` configurations, stall, end of stream, the date proxy, FairPlay and live streams,
  and the YouTube app. Not run for this branch.
- A fast-regime device run with the PR. This run was in the slow regime only.
- The margin of `GetInfoDoesNotBlockOnRateChangeOrSeek` on the device (per-call maxima are not
  logged).

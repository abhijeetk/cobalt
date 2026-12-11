# Seek work: status and priorities

- Date: 2026-12-11. Issue numbers are from `REPORT.md` section 1. Branches: `BRANCHES.md`.
- The order below is a proposal for the owner to confirm.
- Ranking criteria, in this order:
  1. how visible the effect is to users;
  2. how often it happens (measured, not guessed);
  3. how sure we are of the cause;
  4. the cost and risk of the change.

## 1. Done

| Issue | What | Fix | Verified |
|---|---|---|---|
| 1, 2 | Flush HAVE_NOTHING ends seeks early (race) | `b448c4ea45fe7` | Simulator and Apple TV, URL and non-URL (YouTube, MSE page): 0 early `seeked` |
| 3 | Superseded AVPlayer seek relabelled as Presenting | PR 14549 (`7d6796801b4fa`, not landed yet) | Simulator and Apple TV, 0 relabelled Presentings |
| 4 | `SbPlayerGetInfo` blocks on `AVPlayer.currentTime` / `currentDate` | `b67c12d397842`, `706b91b7be800`, `d6c0ecd7cfd7a` | Simulator and Apple TV: 0 slow GetInfo |
| 6 | Stale pre-seek time on device | Same commits as issue 4 | Apple TV: media time is the seek target in 2,334 of 2,334 samples |
| 11 | `currentMediaTime` through `float` | `b67c12d397842` (`CMTimeConvertScale`) | Code |
| 10 (was P4) | AVPlayerItem notifications may write the player state off main | `0e1315173dc1f` on `wip/issue-10-tvos-url-player-notifications-on-main` (from `main_dec_9`) | Simulator nplb: new test red before, green after; 9 of 9 URL player tests pass, 3 runs. Not run on device |
| 8 (from P7) | `Flush` drops `flush_cb` without a player bridge | `4bc9aa2a009ba` on `wip/issue-8-starboard-renderer-flush-without-bridge` (from `main_dec_9`) | Simulator `media_unittests`: new test red (timeout) before, green after; 62 of 62 renderer tests. Defensive: not reachable from the pipeline today |

## 2. Proposed priority of the open work

| # | Item | Why this rank | First step | Size |
|---|---|---|---|---|
| P1 | **Get the done fixes reviewed upstream** (issues 1, 2 and 4; issue 3 lands with PR 14549) | The largest user benefit for the least work: the fixes exist and are verified. Every day they stay local, they drift from main | Reword the `Refs:` trailers on the 3 tvOS commits; talk with the #6178/#10105 author; reopen or link b/492224356; run an Android TV seek smoke test and CI. The owner decides when and where; nothing is posted without them | Small, mostly non-code |
| P2 | **Issue 12: AVPlayer start lag after fast seeks** (new) | Visible: the picture stays frozen 1-2.3 s after `seeked`/`playing`. Seen in 3 of 27 device page runs, and the earlier unexplained short-seek freezes are probably the same thing. Cause unknown, so investigate before fixing | Trace AVPlayer `timeControlStatus` and `reasonForWaitingToPlay` around the seek completion on the Apple TV. Decide from the trace whether Cobalt should report Presenting only when AVPlayer really plays | Medium. Investigation first |
| P3 | **Issue 9: platform stalls ignored** (URL player) | Visible: no `waiting` and no spinner during rebuffering, and currentTime freezes at readyState 3. Verified with a forced stall. Likely to share a design with P2 (when to report "playing" and "not playing"). Issue 1's fix keeps `buffering_state_` at HAVE_NOTHING from Flush, so a stall test is easy (`ISSUE-1-FLUSH-PLAN.md` section 5) | Plan it together with the P2 findings | Medium |
| P4 | ~~Issue 10~~ | Done 2026-12-11, see section 1 | | |
| P5 | **The latest seek ends with `finished=NO`** | PR 14549 reports Presenting for it anyway, and the issue 4 commits clear the pending target. Not reached in any run, so the risk is unknown | Find a way to make it happen (for example an item change during a seek), then decide | Small to medium |
| P6 | **Issue 5: rate and seek are not ordered** | Ordering bug is real, but no visible effect was found: AVPlayer was paused at every seek issue (15 of 15) | Document only, unless P2 or P3 changes the rate path | Small |
| P7 | **Issue 7** (dropped seek before ready). Issue 8 done 2026-12-11, see section 1 | Can't be reached from Chromium. A hang if it ever happens | File as a bug | Small |

## 3. Open checks on the done work (not ranked; do when convenient)

- Simulator: `ended` false after a seek to `duration` while ended and paused (MSE `end` case).
  The Apple TV passes `endedseek`. Run `endedseek` on the simulator, before and after the fix.
- YouTube loading icon after seeks: compare with the old flush behaviour on the device, if it
  still matters.
- `StarboardRendererTest.*` with DCHECKs on (needs owner permission for a new build config).
- The fix commit built without the tracing: skipped by owner decision; CI covers it.
- Test media: source segments 10, 39, 42 and 58 are broken or empty and 61 is short. Use
  `mse/media-b/`.

## 4. Suggested order of the next sessions

1. P1 preparation that needs no posting: reword the `Refs:` trailers in a new branch, so the
   existing branches stay as they are.
2. P2 investigation on a new branch `wip/issue-12-tvos-url-player-start-lag` from the tip of
   `wip/issue-1-starboard-renderer-flush-no-have-nothing`, with tracing first and no fix until the
   cause is known.
3. P3 planned with the P2 results.
4. ~~P4 as a small standalone commit.~~ Done (issue 10), and issue 8 too, each on its own branch
   from `main_dec_9`. Both can go upstream independently of P1.

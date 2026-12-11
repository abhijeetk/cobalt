# Branch history of the seek investigation

This records how the branches for this work came about, so that any result can be traced back to
the commit it was measured on. Nothing here was pushed or posted.

## Lineage

```
main_dec_9 = ae64fb7e1b852  "cobalt: Enable kCobaltFlushStorageOnFreeze by default (#14521)"
 |
 |-- tvos-url-player-nonblocking-getinfo   (2026-12-10, first issue 4 implementation, without PR 14549)
 |     28149efc15095  tvos: Report URL player media time without blocking
 |     70d09ec4a8f57  tvos: Do not report a dropped URL player seek as the media time
 |     b9a23c744fa20  tvos: Do not read the URL player date in SbPlayerGetInfo()
 |
 `-- wip/issue-4-tvos-url-player-nonblocking-getinfo   (2026-12-10, issue 4 rebased onto PR 14549)
       7d6796801b4fa  tvos: Drop completions of superseded URL seeks          (PR 14549, applied from its diff)
       b67c12d397842  tvos: Report URL player media time without blocking      (= 28149efc15095 on the PR)
       706b91b7be800  tvos: Do not report a dropped URL player seek as the media time (= 70d09ec4a8f57)
       d6c0ecd7cfd7a  tvos: Do not read the URL player date in SbPlayerGetInfo()       (= b9a23c744fa20)
        |
        `-- wip/issue-1-starboard-renderer-flush-no-have-nothing   (2026-12-10, from d6c0ecd7cfd7a)
              b448c4ea45fe7  media: Do not report BUFFERING_HAVE_NOTHING from StarboardRenderer::Flush()
              3e8a172f98154  seek-investigation: Add notes, test pages, tools and logs (this folder)
              ec153c46b89fc  DO NOT SUBMIT: Add [ABHIJEET][SEEK] seek tracing
              def9349b0b28c  seek-investigation: Record the tracing commit in BRANCHES.md
              ed233fdc86e1b  seek-investigation: Record issue 12 and prioritize open work
              <next>         seek-investigation: Record issues 8 and 10 branches

wip/issue-1-starboard-renderer-flush-no-have-nothing at b448c4ea45fe7
 |
 `-- wip/issue-1-8-10-combined   (2026-12-11, issues 1, 8 and 10 together, rebuilt in rule order)
       f240ea31ad6fa  tvos: Run AVPlayerItem notification handlers on the main queue   (= 0e1315173dc1f)
       e2ca44ad3e808  media: Run flush_cb in StarboardRenderer::Flush without a player bridge (= 4bc9aa2a009ba)
       43ed30b26e28b  seek-investigation: Add notes, test pages, tools and logs       (= 3e8a172f98154)
       22281e8b9d0b1  seek-investigation: Add issue 10 implementation notes           (= a42aeca51631a)
       d6666dba6698e  seek-investigation: Add issue 8 implementation notes            (= 184d888b89785)
       04e172cc8af31  seek-investigation: Record the tracing commit in BRANCHES.md    (= def9349b0b28c)
       7bafda639fc78  seek-investigation: Record issue 12 and prioritize open work    (= ed233fdc86e1b)
       6355e93537569  seek-investigation: Record issues 8 and 10 branches             (= 2115d63ba451a)
       538fe3d0b3dd3  DO NOT SUBMIT: Add [ABHIJEET][SEEK] seek tracing                (= ec153c46b89fc, conflicts resolved)
       <next>         seek-investigation: Record the combined branch

main_dec_9 = ae64fb7e1b852   (independent branches: each fix can land without the stack above)
 |
 |-- wip/issue-10-tvos-url-player-notifications-on-main   (2026-12-11)
 |     0e1315173dc1f  tvos: Run AVPlayerItem notification handlers on the main queue
 |     a42aeca51631a  seek-investigation: Add issue 10 implementation notes
 |
 `-- wip/issue-8-starboard-renderer-flush-without-bridge   (2026-12-11)
       4bc9aa2a009ba  media: Run flush_cb in StarboardRenderer::Flush without a player bridge
       184d888b89785  seek-investigation: Add issue 8 implementation notes

main_dec_9 = ae64fb7e1b852
 |
 `-- wip/p1-upstream-ready   (2026-12-11, fix commits only, messages ready for upstream; no notes, no tracing)
       d5e6df3104dbf  tvos: Drop completions of superseded URL seeks          (= 7d6796801b4fa, PR 14549)
       a001128d87ef3  tvos: Report URL player media time without blocking      (= b67c12d397842, reworded)
       d80d565130edb  tvos: Do not report a dropped URL player seek as the media time (= 706b91b7be800, reworded)
       d443ee5bbbbcb  tvos: Do not read the URL player date in SbPlayerGetInfo()       (= d6c0ecd7cfd7a, reworded)
       e62d9227dfd68  media: Do not report BUFFERING_HAVE_NOTHING from StarboardRenderer::Flush() (= b448c4ea45fe7)
       d96139e1989b8  tvos: Run AVPlayerItem notification handlers on the main queue   (= 0e1315173dc1f, reworded)
       4afcc6d57b0ba  media: Run flush_cb in StarboardRenderer::Flush without a player bridge (= 4bc9aa2a009ba, reworded)
```

Branch names follow `wip/issue-<number>-<topic>`, where the number is the issue number in
`REPORT.md`.

Issues 8 and 10 were branched from `main_dec_9`, not stacked, because they can land on their own
(`PRIORITIES.md`). Their fix commits apply cleanly on `b448c4ea45fe7`. Issue 10's conflicts only
with the DO NOT SUBMIT tracing commit `ec153c46b89fc`. Their notes live on their own branches, not
in this folder: read them with `git show <branch>:seek-investigation-20261209/ISSUE-<n>-IMPLEMENTATION.md`.

## What each branch is for

On `wip/issue-1-8-10-combined`, commits are named by their hashes on the branch where they were
made. The notes copied from the other branches keep those original hashes (for example the
tracing commit is `ec153c46b89fc` there and `538fe3d0b3dd3` here): use the table in the lineage
above to map them.

| Branch | Purpose | Main documents |
|---|---|---|
| `main_dec_9` | The base that was investigated (issues A1 to E20) | `REPORT.md` |
| `tvos-url-player-nonblocking-getinfo` | First implementation of the issue 4 fix (SbPlayerGetInfo blocking), test-first, in 3 commits. Kept for comparison: it has no PR 14549 underneath | `GETINFO-FIX-IMPLEMENTATION.md`, `GETINFO-FIX-DEVICE.md` |
| `wip/issue-4-tvos-url-player-nonblocking-getinfo` | The same 3 commits rebased onto PR 14549 (issue 3) | `GETINFO-FIX-REBASE.md` |
| `wip/issue-1-8-10-combined` | All fixes so far in one branch: issues 1 to 4, 6, 8, 10 and 11. Built from `b448c4ea45fe7`: the issue 10 and 8 fix commits first (same patches as on their branches, checked with `git patch-id`), then the notes, then the tracing at the tip. Two conflicts in the tracing commit were resolved by keeping the fix and its trace lines: in `application_player.mm` the trace logs stay before `updatePlayerStateOnMainThread:`; in `StarboardRenderer::Flush` the null-bridge trace now says "running flush_cb". Note: the trace lines in the two notification handlers read `_ticket` on the posting thread, which the fix commit does not | this file (section "Which results were measured where") |
| `wip/issue-10-tvos-url-player-notifications-on-main` | Issue 10 fix: AVPlayerItem stalled and end notifications run `updatePlayerState` on main (in place on main, else `dispatch_async`). nplb test `url_player_item_notification_test.mm`, red then green | `ISSUE-10-IMPLEMENTATION.md` (on that branch) |
| `wip/issue-8-starboard-renderer-flush-without-bridge` | Issue 8 fix: `Flush` runs `flush_cb` when `player_bridge_` is null, `state_` unchanged. Defensive: not reachable from the pipeline today. Test `StarboardRendererTest.FlushWithoutPlayerBridgeRunsFlushCallback`, red (timeout) then green | `ISSUE-8-IMPLEMENTATION.md` (on that branch) |
| `wip/p1-upstream-ready` | P1: the 7 fix commits only, from `main_dec_9`, same patches (`git patch-id`), messages reworded: `Refs:` trailers removed, `Bug: TBD` where no bug number is known. Tree equals the combined branch without notes and tracing. Full simulator suites run | `P1-UPSTREAM-PREP.md` |
| `wip/issue-1-starboard-renderer-flush-no-have-nothing` | Issue 1 (and 2) fix, stacked on the issue 4 branch by owner decision. The PR 14549 dependency is described in `ISSUE-1-FLUSH-PLAN.md` | `ISSUE-1-FLUSH-PLAN*.md`, `ISSUE-1-IMPLEMENTATION.md`, `ISSUE-1-SEEKEND.md`, `ISSUE-1-MSE.md` |

## Commit rules on these branches

- Code changes and notes are kept apart. Each fix is its own commit, with its tests in the same
  commit, so it builds and passes on its own and can be cherry-picked without the notes.
- The investigation folder (notes, test pages, tools, logs) goes in a separate commit at the tip of
  the branch. Leave it out when sending a fix upstream.
- The `[ABHIJEET][SEEK]` tracing is its own commit, `ec153c46b89fc` ("DO NOT SUBMIT"), at the tip
  (owner decision, 2026-12-11). Before that it was kept uncommitted. Never send it upstream.
  - The pre-commit clang-format hook rewrapped its `LOG` lines. Only line breaks changed, and the
    logged text is the same. The tip was rebuilt after the commit (`cobalt media_unittests`,
    simulator, rc 0).
  - `seek-tracing-logs-at-b448c4ea45fe7.patch` is the tracing before that rewrap. The older
    `seek-tracing-logs.patch` is an earlier version.
- Order of commits on a branch: fix commits first, then the notes commit, then the tracing commit.
  To build or test a fix without the tracing, check out the fix commit, or revert
  `ec153c46b89fc` in a scratch tree.
- Building the fix commit on its own, without the tracing, was skipped by owner decision
  (2026-12-11). The separation of the commits stands in for it, and CI covers it when the fix goes
  for review.
- To be fixed before anything goes upstream:
  - The `Refs: seek-investigation-20261209/...` trailers on `b67c12d397842`, `706b91b7be800` and
    `d6c0ecd7cfd7a` point to local files. Reword them (for example to a bug ID) or remove them.
  - `7d6796801b4fa` is PR 14549 and lands through that PR.
  - Done on `wip/p1-upstream-ready` (2026-12-11, `P1-UPSTREAM-PREP.md`): the trailers are removed.
    Five commits now end with `Bug: TBD`, which the owner replaces with real bug numbers.

## Which results were measured where

| Results | Build | Logs (`runs/`) |
|---|---|---|
| Baseline investigation | `main_dec_9` plus tracing | `sim-*`, `getinfo-*`, `verify-*` |
| Issue 4, first implementation | `tvos-url-player-nonblocking-getinfo` plus tracing | `impl-*`, `device-*` (before rebase) |
| Issue 4 on PR 14549, issue 1 baseline | `d6c0ecd7cfd7a` plus tracing | `wip-sim-*`, `wip-device-*` |
| Issue 1 fix | `b448c4ea45fe7` plus tracing | `impl-issue1-*`, `device-issue1-*`, `seekend-*`, `mse-*`, `youtube-device-*` |
| Issue 10 fix | `0e1315173dc1f` (no tracing), simulator nplb | scratchpad only; summary in `ISSUE-10-IMPLEMENTATION.md` |
| Issue 8 fix | `4bc9aa2a009ba` (no tracing), simulator `media_unittests` | scratchpad `issue8/`; summary in `ISSUE-8-IMPLEMENTATION.md` |
| Combined branch, simulator | `538fe3d0b3dd3` (with tracing) | scratchpad `combined/`. Build `cobalt nplb media_unittests` rc 0. `media_unittests` `StarboardRendererTest.*:StarboardRendererWrapperTest.*:StarboardRendererClientTest.*`: 64 of 64. nplb `SbUrlPlayer*:SbPlayerUrlTest*`: 13 of 13, 3 runs. No full suites, no device and no page runs |
| P1 branch, simulator, full suites | `4afcc6d57b0ba` (no tracing), compared with `main_dec_9` | scratchpad `p1/`. Build rc 0. `media_unittests` 6,787 of 6,799 pass, nplb 250 pass, 4,006 skip of 4,300; every failure and crash also happens on `main_dec_9`. Targeted: 64 of 64, 13 of 13. Summary in `P1-UPSTREAM-PREP.md` |
| Issue 1 "base" comparisons | `b448c4ea45fe7` plus tracing, with the fix reverse-applied in the working tree (no checkout) | `seekend-sim-base-*`, `mse-sim-base-*` |

## Where the other files are

- `test-pages/`: copies of the test pages served from
  `/Users/abhijeet/Desktop/upstream-v1/test-pages/hls-urlplayer/` (`hls-seek-ticket-test.html`,
  `seek-end-test.html`, `mse-seek-test.html`) and the manifest of the MSE media `mse/media-b/`.
  The media itself is not copied. Rebuild it with
  `mse/make_media.py <filtered playlist> <out dir> 24` from source segments 11 to 34 (see
  `ISSUE-1-IMPLEMENTATION.md` section 10.3).
- `tools/scratchpad/`: the scripts, analyzers and patches that were kept in the session scratchpad
  (`/private/tmp/claude-501/s/861199886679/scratchpad/`), copied here because that folder is
  temporary. Logs and build outputs are not copied.
- `impl/`, `impl-device/`, `seekend/`, `mse/`, `probe/`, `getinfo-fix/`: the run scripts used by the
  documents.

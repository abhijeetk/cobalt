# Review of the review: ISSUE-1-FLUSH-PLAN-REVIEW.md

- Date: 2026-12-10
- Reviewed: `ISSUE-1-FLUSH-PLAN-REVIEW.md`, which reviews `ISSUE-1-FLUSH-PLAN.md`.
- Branch: `wip/issue-1-starboard-renderer-flush-no-have-nothing`, HEAD `d6c0ecd7cfd7a`.
- Method: rechecked by hand where marked, against code at HEAD (`git show HEAD:<path>`),
  git history, `gn args` (read-only) and the `runs/wip-*` logs. Nothing was built or run, and no
  code was changed.
- Labels:
  - **RECHECKED**: confirmed here.
  - **NOT RECHECKED**: accepted on the reviewer's evidence only.
  - **DISAGREE**: contradicted by evidence here.
- Updated 2026-12-10 (round 2), after the review was revised in response to this file. See the
  section "Round 2" at the end. Rows 8 and 12 in the table below are superseded by it.

## Verdict

I agree with the review's verdict and with all five required changes. Option (a) stays the
proposed fix. The one factual disagreement was minor: the device build parallelism (row 8). It is resolved in
round 2.

Two open points need a decision from the owner before implementation:

- **Branch base.** The review asks for the fix on `main`. The current issue 1 branch was created
  from the tvOS branch on the owner's instruction.
- **Talk to the author of #6178 / #10105 before sending.** I agree.

## Rechecked rows

| Review row | Claim | Result | Evidence |
|---|---|---|---|
| 1 | `Flush()` calls `PrepareForSeek`, sets HAVE_NOTHING, posts it, then runs or defers `flush_cb` | RECHECKED, agree | `media/starboard/starboard_renderer.cc:420-452` at HEAD; post at `:437-443`; deferral to `pending_flush_cb_` at `:446-448` |
| 2 | HANDLED 21 / 9, IGNORED 33 / 44 | RECHECKED, agree | `grep -c` over `runs/wip-{sim,device}-{single,double,triple}*.log`: sim HANDLED 21, IGNORED 33; device HANDLED 9, IGNORED 44. `FinishSeek -> queue seeked ready_state=2` is also 21 / 9, one per handled HAVE_NOTHING |
| 3 | #6178 added the post behind a default-off flag; #10105 made it unconditional | RECHECKED, agree | `8f40ac4c833d2` "[media] Refactor Buffer State Change in StarboardRenderer (#6178)" adds a feature with `base::FEATURE_DISABLED_BY_DEFAULT`; `a2619bd803102` "media: Enable buffering state during flush by default (#10105)" |
| 3 (cont.) | #9490 experiment setting; 27.lts cherry-pick | RECHECKED, agree | `b1fba746b9ff1` "media: Add H5vcc setting for flush buffering state (#9490)"; `2d261c53da980` "Cherry pick PR #10105: media: Enable buffering state during flush by default" |
| 3 (cont.) | #6178 and #10105 share one author | RECHECKED, agree | `git log -1 --format=%an` gives the same author for `8f40ac4c833d2` and `a2619bd803102` |
| 4 | `RendererImpl` absorbs sub-renderer HAVE_NOTHING while not playing | RECHECKED, agree | `media/renderers/renderer_impl.cc:812-815`: `WaitingForEnoughData()` returns false unless `state_ == STATE_PLAYING` |
| 5 | FlingingRenderer precedent | RECHECKED, agree | `content/browser/media/flinging_renderer.cc:76-80`: `Flush` only runs `flush_cb`. `:82-94`: `StartPlayingFrom` sends HAVE_ENOUGH, with the comment that without it Blink does not get "the appropriate seek completion signals" |
| 6 | Branch base is main plus 4 unlanded tvOS commits | RECHECKED, agree | `git log ae64fb7e1b852..HEAD`: `7d6796801b4fa`, `b67c12d397842`, `706b91b7be800`, `d6c0ecd7cfd7a` |
| 7 | `Refs:` to local files is wrong for a public commit | Agree | The paths exist only in this checkout's untracked folder. The same applies to the `Refs:` trailers already on `b67c12d397842`, `706b91b7be800` and `d6c0ecd7cfd7a` (see "Additional points") |
| 8 | Device build should be `-j25`, not `-j50` | **DISAGREE** | The user's recorded build command is `ninja -C out/tvos-arm64-device_qa cobalt nplb media_unittests -j50`. `deploy-tvos.md:13` uses `-j14`. No `-j25` source was found. Parallelism does not affect correctness; keep `-j50` |
| 9 | A seek to the end may never finish after (a) | Code RECHECKED; risk still UNVERIFIED | `html_media_element.cc:3858-3860`: `TimeChanged` calls `FinishSeek` only if `ready_state_ >= kHaveCurrentData`. Whether any port reports EndOfStream after a seek without Presenting is not shown by any run |
| 22 | Simulator QA build has DCHECKs off | RECHECKED, agree; also true for device | `gn args out/tvos-arm64-simulator_qa --list=dcheck_always_on --short` and the same for `out/tvos-arm64-device_qa` both give `dcheck_always_on = false`. A DCHECK-on run needs a different build. Creating one is a build-config change and needs the owner's permission |
| Out of scope | Null `player_bridge_` returns without `flush_cb` | RECHECKED, agree | `starboard_renderer.cc:425-427`. This is REPORT issue 8; 0 hits in 19 earlier runs (`REPORT.md` F). File separately |

## Rows not rechecked

Rows 10 to 21 are accepted on the reviewer's evidence; I did not recheck them:

- the WMPI pending-seek flag;
- readyState 2 firing `waiting` and `FinishSeek`;
- the forwarding-only layers;
- the order of HAVE_ENOUGH after the fix;
- the DCHECK in WMPI;
- the test analysis;
- the deferred-flush coverage gap;
- the stale HAVE_ENOUGH case;
- "two threads, one process".

Row 12 (one early `seeked` per handled HAVE_NOTHING) is consistent with the equal counts in
row 2. That is a count match, not a pairing check.

## Agreement with the requested plan changes

| Change | Position | Note |
|---|---|---|
| 1. Remove `Refs:`; explain with code and history; reference b/492224356 | Agree | The commit should stand alone for an upstream reader |
| 2. Base on `main`, separate from the tvOS commits | Agree in principle; owner decision | Conflicts with the owner's earlier choice to branch from the tvOS branch. Re-measuring on `main` alone is the only way to show (a) works without `7d6796801b4fa`. If it stays stacked, the plan must say that its URL player results depend on PR 14549 landing first |
| 3. Seek-to-end, seek-while-paused, non-URL YouTube on tvOS, one Android TV build | Agree | The non-URL path shares the code, and the #9490 experiment ran there. The test page server has no MSE/DASH seek page (plan finding); that path likely needs the YouTube app or a new page |
| 4. DCHECK-on run of `StarboardRendererTest.*` | Agree | Needs a DCHECK-on build. See row 22 and the build-config rule |
| 5. Keep test 1, merge or drop test 2, add a deferred-flush test | Agree | The deferred path (`pending_flush_cb_`, `:446-448`) is the only other way `Flush` completes, so it deserves its own test |
| 6. Add the "seek never finishes" risk; keep a kill switch ready | Agree on the risk; neutral on the kill switch | The URL player "not ready" drop is issue 7 and was never reached from Chromium (`REPORT.md` B10). A kill switch reintroduces the flag that #10105 removed. Offer it only if a reviewer asks |
| 7. Cite FlingingRenderer | Agree | Rechecked above |
| 8. Talk with the #6178 / #10105 author | Agree | The "neutral impact" result is not reproducible here and may rest on data we do not have |
| 9. `-j50`→`-j25`; "two processes"; null-bridge bug | Disagree on `-j25`; agree on the rest | See row 8 |

## Additional points the review did not raise

1. **`Refs:` trailers already exist on the tvOS branch.** `b67c12d397842`, `706b91b7be800` and
   `d6c0ecd7cfd7a` end with `Refs: seek-investigation-20261209/...`. The owner asked for this
   on the local `wip/` branch. Before any of these commits goes upstream, the same objection
   applies: the trailers should be reworded (for example to a bug ID) or removed.
2. **PR #10105's review discussion was not read.** The author's reasoning and the experiment
   context may be in the PR thread. A read-only look (`gh pr view 10105 -R youtube/cobalt
   --comments`) is cheap and should come before contacting the author.
3. **Seek while paused needs a defined pass criterion.** After (a), HAVE_ENOUGH for a paused
   seek must still arrive and finish the seek, through Presenting. On the URL player, the
   pending-seek target from `b67c12d397842` and the PR 14549 ticket check both affect this, so
   measure it on both bases if the branch is moved to `main`.
4. **The early-`seeked` metric depends on tracing that exists only in the working tree.** The
   pass criteria in the plan (HANDLED / IGNORED counts) come from uncommitted `[ABHIJEET][SEEK]`
   logs. That is fine for local verification, but upstream reviewers will need a page-level
   metric. The test page's `seeked` readyState and `seekMs` already provide one.

## Proposed next steps

1. Owner decision: base the issue 1 work on `main`, or keep it stacked on the tvOS branch.
2. Read the PR #10105 discussion (read-only).
3. Update `ISSUE-1-FLUSH-PLAN.md` with the agreed changes above.
4. Then implement test-first as planned.

## Round 2: re-review of the revised ISSUE-1-FLUSH-PLAN-REVIEW.md

The revised review takes in every point from round 1. All of it was rechecked here against
the code, the logs, git history and GitHub (read-only).

### Changes in the revised review

| Revised item | Result | Evidence |
|---|---|---|
| Row 8 withdrawn; `-j50` kept | Agree. My round-1 evidence was partly wrong | I cited a device_qa `-j50` command from my memory index. The memory file itself (`feedback_build_command.md`) says `ninja -C out/tvos-arm64-simulator_qa cobalt nplb media_unittests -j50` and "always use simulator_qa". So the reviewer is right that the index and the file disagree. I could not see the cobalt-upstream `-j25` record. Conclusion unchanged: parallelism does not affect correctness |
| Row 12 verified by pairing | RECHECKED, agree | Sequence scan over `runs/wip-{sim,device}-{single,double,triple}*.log`: every `HANDLED state=0` is followed by `FinishSeek -> queue seeked ready_state=2` before any other `FinishSeek` (sim 21/21, device 9/9). There are 0 readyState-2 `seeked` events without a handled HAVE_NOTHING. This replaces my round-1 note that row 12 was only a count match |
| Row 16 narrowed: the real remaining case is EOS after a seek to the end | Agree | Same as my round-1 point on change 6 |
| Row 22 extended to both QA builds | RECHECKED, agree | Same check as round 1 |
| Change 2 is now an owner decision | Agree | Wording matches round 1 |
| Change 3: paused-seek pass criterion (ends through Presenting, readyState >= 3 at `seeked`) | Agree | On the URL player the seek completion reports Presenting regardless of rate. The fix therefore leaves exactly one HAVE_ENOUGH per seek as the end signal. Not run yet |
| Change 3: judge by a page-level metric | Agree | Same as my round-1 point 4 |
| Change 8: read PR #10105 first | Done here; results below | |
| Change 10: `Refs:` trailers on the tvOS commits | RECHECKED, agree | `git log -1 --format=%B`: present on `b67c12d397842`, `706b91b7be800` and `d6c0ecd7cfd7a`; absent on `7d6796801b4fa` |

### PR discussions (read-only, nothing posted)

- **#10105** (merged 2026-04-17):
  - The description is the whole rationale: "Experiment results indicate that reporting the
    buffering state during flush operations has a neutral impact ... aligning Cobalt with
    Chromium's default implementation for consistency."
  - The only comments are an automated code-review bot ("no feedback") and one approval without
    a comment.
  - No experiment data, metric names or seek-specific analysis are in the thread.
- **#6178** (merged 2025-07-11):
  - Its stated aim: "refactors buffer state change as `OnBufferingStateChange()`, which can be
    used to report buffering is empty when there is a audio/video underflow" (Issue: 307362589).
  - It does not mention reporting on flush as a goal of its own.
- **#9490**:
  - Adds the H5vcc setting "to control the behavior of reporting buffering state during a media
    flush operation" for the experiment (Issue: 492224356).
  - It gives no expected effect on seeks.

What this changes:

- The review's row on "neutral impact" stays UNVERIFIED. The PR thread has no data to check it.
- The thread gives no reason beyond "align with Chromium", which the review shows to be wrong.
  So nothing found argues for keeping the post on flush.
- The original underflow goal of #6178 (issue 307362589) is separate from flush. That supports
  the review's advice to keep "report HAVE_NOTHING only while playing" as its own change.
- Still worth asking the author: which metrics the experiment used, and whether it covered seek
  timing. That is a conversation, not something the code can answer.

### Remaining points from me

1. **Reference both bug IDs in the new commit and bug:** 492224356 (the flush experiment) and
   307362589 (the underflow goal of #6178). This lets a reader see that the flush post and the
   underflow report are different things.
2. **Housekeeping, not part of the plan:** my memory index entry for the build command says
   device_qa while the file says simulator_qa. I will correct the index line to match the file.

### Round 2 verdict

No further objections to the revised review. The plan can be updated with the review's changes
1 to 10, plus point 1 above. The open owner decision is still the branch base.

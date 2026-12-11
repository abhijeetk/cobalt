# Review: ISSUE-1-FLUSH-PLAN.md

- Date: 2026-12-10
- Reviewed: `ISSUE-1-FLUSH-PLAN.md` (branch `wip/issue-1-starboard-renderer-flush-no-have-nothing`,
  HEAD `d6c0ecd7cfd7a`; branch and HEAD confirmed to match).
- Method: an independent reviewer (no prior conclusions given) read the plan, the logs and
  scratch files it cites, and the code at `d6c0ecd7cfd7a`. Read-only; nothing was built or run.
  Its key claims were then rechecked by hand.
- Labels: **VERIFIED** (rechecked in code, git history or log), **REVIEWER** (reviewer's
  evidence, not rechecked), **UNVERIFIED** (not established), **WRONG** (refuted).
- Updated 2026-12-10 after `ISSUE-1-FLUSH-PLAN-REVIEW-01.md` (review of this review): row 8
  withdrawn, row 12 verified, branch base made an owner decision, kill switch softened, and new
  points on `Refs:` trailers, PR #10105 discussion, paused seeks and page-level metrics.

## Verdict

The diagnosis is right and option (a) is the right fix: keep setting `buffering_state_ =
BUFFERING_HAVE_NOTHING` in `Flush()`, but do not post it to the client. No claim in sections 1-3
was found wrong. Before it goes ahead, change five things:

1. Remove the local `Refs: seek-investigation-20261209/REPORT.md ...` line from the commit message.
2. Decide the branch base (owner decision). The branch sits on four unlanded tvOS commits on
   purpose. If it stays there, state that the URL player results depend on PR 14549
   (`7d6796801b4fa`) landing first; on main alone they must be re-measured.
3. Merge or drop the second test, and add a deferred-flush test.
4. Add seek-to-end and seek-while-paused checks.
5. Make the production non-URL path (YouTube through SbPlayer on tvOS and Android TV) a
   required check before landing, not "later".

## Rechecked claims

| # | Plan claim | Status | Evidence |
|---|---|---|---|
| 1 | `Flush()` calls `PrepareForSeek`, sets HAVE_NOTHING and posts it, then runs or defers `flush_cb` | VERIFIED | `media/starboard/starboard_renderer.cc:425-452` at `d6c0ecd7cfd7a` |
| 2 | Log counts: HANDLED 21 (sim) / 9 (device); IGNORED 33 / 44 | VERIFIED | `grep -c` over `runs/wip-{sim,device}-{single,double,triple}-*.log`. Including the destroy and pause/play logs gives 35 / 46 IGNORED, so the plan's file set is the right one |
| 3 | History: #6178 added the post behind a default-off flag; #10105 made it unconditional | VERIFIED | `8f40ac4c833d2` (2025-07-11, #6178) adds `kCobaltReportBufferingStateDuringFlush` with `base::FEATURE_DISABLED_BY_DEFAULT`; `a2619bd803102` (2026-04-17, #10105) "media: Enable buffering state during flush by default" |
| 4 | `RendererImpl` absorbs sub-renderer HAVE_NOTHING while not playing | VERIFIED | `media/renderers/renderer_impl.cc:812-815`: `WaitingForEnoughData()` returns false if `state_ != STATE_PLAYING` |
| 5 | Missing precedent: FlingingRenderer | VERIFIED | `content/browser/media/flinging_renderer.cc:76-94`: `Flush` reports nothing ("we can no-op the call"), and the comment says without HAVE_ENOUGH "WMPI will never get back to BUFFERING_HAVE_ENOUGH. This prevents Blink from getting the appropriate seek completion signals" |
| 6 | Branch base | VERIFIED | `d6c0ecd7cfd7a` = main `ae64fb7e1b852` + 4 unlanded tvOS commits: `7d6796801b4fa` (superseded seeks, PR 14549), `b67c12d397842`, `706b91b7be800`, `d6c0ecd7cfd7a` (GetInfo work). Those touch only `application_player.mm` and an nplb test, so the fix applies to main cleanly. All measurements include them |
| 7 | Commit message `Refs: seek-investigation-20261209/REPORT.md issues 1 and 2` | **WRONG** for a public commit | Plan line 338. Public commit text must be self-contained; no local files |
| 8 | Device build `-j50 (user memory)` | Withdrawn (records conflict; `-j50` is fine) | Plan line 386. The cobalt-github memory (2026-06-26) says `-j50`; an older cobalt-upstream memory (2026-06-17) says `-j25`. The cobalt-github memory index says device_qa, its file says simulator_qa. Parallelism does not affect correctness |
| 9 | Seek to the end may never finish after (a) | Code VERIFIED, risk UNVERIFIED | `html_media_element.cc:3858-3860` `TimeChanged` finishes a seek only if `ready_state_ >= kHaveCurrentData`; after the seek readyState is 1. If a port reports EndOfStream after a seek without a Presenting, the seek would stay open. Whether any port or AVPlayer does that is UNVERIFIED |

## Reviewer findings not rechecked (REVIEWER)

| # | Finding | Evidence given | Sev |
|---|---|---|---|
| 10 | WMPI drops buffering changes while `IsPendingSeek()`; the flag is cleared just before `seeked_cb_` | `web_media_player_impl.cc:2299`; `pipeline_controller.cc:149,345,348` | - |
| 11 | readyState 2 while seeking fires `waiting` and calls `FinishSeek` | `html_media_element.cc:2323,2327` | - |
| 12 | Every early `seeked` pairs with one handled flush HAVE_NOTHING (21/21 sim, 9/9 device, all readyState 2) | **VERIFIED 2026-12-10** by pairing, not just counts: in `runs/wip-{sim,device}-{single,double,triple}-*.log`, each `HANDLED state=0` is followed by a `FinishSeek -> queue seeked ready_state=2` (21/21, 9/9), and no readyState-2 `seeked` appears without one | - |
| 13 | Nothing else depends on the flush HAVE_NOTHING: wrapper, MojoRendererService, MojoRenderer and StarboardRendererClient only forward it; bypass mode gets only time and stats callbacks; no `kCobalt*` flag left; `FlushAndSuspendActiveRenderers` does not call Flush | `starboard_renderer_wrapper`, `mojo_renderer_service.cc:192-197`, `mojo_renderer.cc:212-217`, `starboard_renderer_client.cc:167-172` | - |
| 14 | After the fix, the new seek's HAVE_ENOUGH always reaches WMPI after `OnPipelineSeeked` (Seek runs only in `StartPlayingFrom`; `OnSeekDone` is posted after it; old tickets are dropped) | `pipeline_impl.cc:1075,1087`; `sbplayer_bridge.cc:496,1232-1234` | - |
| 15 | The fix removes a possible WMPI debug-check failure (`DCHECK_GT(highest_ready_state_, kReadyStateHaveCurrentData)` in the HAVE_NOTHING branch) | `web_media_player_impl.cc` | low |
| 16 | New risk: any path that never reports Presenting after a seek now leaves the element seeking forever, instead of ending early by chance. The real remaining case is seek to end with EOS (row 9). The URL player's "not ready to play" drop (`application_player.mm:653-664`) was never reached from Chromium (`REPORT.md` B10) | `application_player.mm:653-664`; `REPORT.md` B10 | med |
| 17 | Test 1 `FlushDoesNotReportBufferingStateChange` fails before the fix and passes after (by code read, not compiled) | `starboard_renderer_unittest.cc` fixture with `NiceMock<MockRendererClient>` | - |
| 18 | Test 2 `SeekReportsOnlyHaveEnoughWhenPresenting` fails today only for the same reason as test 1; its media-time part repeats `GetMediaTimeReportsSeekTimeAfterBackwardSeek` | `starboard_renderer_unittest.cc:552-599` | low |
| 19 | No test covers a Flush deferred by an in-flight demuxer read (`pending_flush_cb_`) | `starboard_renderer.cc:447-449`, `:1020-1033` | low |
| 20 | Stale HAVE_ENOUGH posted before Flush: (a) does not make it worse; keeping it as a separate change is fine | - | low |
| 21 | Option (b) says "two processes"; on tvOS the StarboardRenderer and MojoRenderer threads are in one process | logs (one pid) | low |
| 22 | The QA builds have DCHECKs off, so the `StartPlayingFrom` DCHECK is never exercised | **VERIFIED** for both: `gn args out/tvos-arm64-{simulator,device}_qa --list=dcheck_always_on --short` gives `dcheck_always_on = false`. A DCHECK-on run needs a new build config, which needs the owner's permission | med |

## Revalidation of b/492224356 ("[C26] Verify reporting buffer state during flush")

The bug is marked FIXED. It asked whether enabling `kCobaltReportBufferingStateDuringFlush`
causes issues. It does. Rechecked from git history and code:

| Commit | Date | Change | Status |
|---|---|---|---|
| #6178 `8f40ac4c833d2` | 2025-07-11 | Adds the post in `Flush()` behind `kCobaltReportBufferingStateDuringFlush` (`base::FEATURE_DISABLED_BY_DEFAULT`). Stated aim: report underflow | VERIFIED |
| #9490 `b1fba746b9ff1` | 2026-03-13 | 26.android: H5vcc setting `Media.ReportBufferingStateDuringFlush` for an experiment (`Issue: 492224356`) | VERIFIED |
| #10105 `a2619bd803102` | 2026-04-17 | Removes the switch; the post is always on (`Issue: 492224356`). Cherry-picked to 27.lts as `2d261c53da980` | VERIFIED |

The two reasons #10105 gives:

- **"aligning Cobalt with Chromium's default implementation": WRONG.**
  - `RendererImpl` calls `client_->OnBufferingStateChange(BUFFERING_HAVE_NOTHING, ...)` only in
    the underflow branch (`media/renderers/renderer_impl.cc:793-795`). That branch needs
    `WaitingForEnoughData()`, which returns false unless `state_ == STATE_PLAYING` (`:812-815`).
  - `RendererImpl::Flush()` has no `OnBufferingStateChange` call.
  - `FlingingRenderer::Flush()` is a no-op (`content/browser/media/flinging_renderer.cc:76-80`).
  - `VideoRendererImpl::Flush()` does post HAVE_NOTHING, but its client is `RendererImpl`, which
    absorbs it.
- **"Experiment results indicate a neutral impact": UNVERIFIED** (the data is not available
  here). The experiment ran on 26.android (non-URL SbPlayer path). The harm is a race that hits
  only some seeks, and `currentTime` stays correct, so an aggregate playback metric could miss it
  (inference).

Harm it causes (VERIFIED): an early `seeked` at readyState 2. YouTube on Apple TV, one seek:
`seeked` about 854 ms before the platform reached the target. `runs/wip-*`: 21 (sim) and 9
(device) handled flush HAVE_NOTHING, each followed by `FinishSeek` at ready_state 2.
Observed only with the tvOS URL player; the non-URL path shares the code (UNVERIFIED by run).

What follows for the plan:
- Reference b/492224356 in the bug and the commit message (by bug ID, not by local files).
  Either reopen it or file a new bug that links to it.
- Option (a) restores the default from before #10105.
- Keep the underflow goal of #6178 as a separate change: report HAVE_NOTHING only while
  playing, as `RendererImpl` does.
- #6178, #9490 and #10105 share one author, so talk with them before sending the change.

## Existing bug found on the way (out of scope)

`StarboardRenderer::Flush()` returns early when `player_bridge_` is null and never runs
`flush_cb` (`starboard_renderer.cc:425-427`, VERIFIED). The pipeline seek would then hang. The plan
does not change this; file it separately.

## Changes to make to the plan (priority order)

1. Commit message: remove the `Refs:` line. Explain using the code instead:
   `RendererImpl::WaitingForEnoughData`, FlingingRenderer, and the history of #6178 and #10105.
2. Branch base (owner decision): main (`ae64fb7e1b852`) or the current tvOS stack. URL player
   results after (a) were measured with `7d6796801b4fa` (superseded seeks) underneath. Without
   it, a relabelled Presenting from a cancelled seek could still end a URL seek early. If the
   branch stays stacked, say that the URL player results depend on PR 14549 landing first;
   otherwise re-measure on main alone.
3. Verification gates before landing:
   - seek to the end (`currentTime = duration`, and near the end) on the URL player and on SbPlayer;
   - seek while paused. Pass: the seek ends through Presenting (HAVE_ENOUGH), with readyState
     >= 3 at `seeked`. Measure on both bases if the branch moves to main;
   - YouTube (non-URL, SbPlayer) on tvOS, plus at least one Android TV build. The test server
     has no MSE/DASH seek page, so this needs the YouTube app or a new page;
   - judge by a page-level metric (`seeked` readyState and seek time from the test page), not
     by the HANDLED/IGNORED counts, which come from uncommitted `[ABHIJEET][SEEK]` tracing.
4. Run `StarboardRendererTest.*` in a build with DCHECKs on (Linux or a debug tvOS build). Both
   QA builds have DCHECKs off; creating a DCHECK-on build needs the owner's permission.
5. Tests: keep test 1; merge test 2's "HAVE_ENOUGH only on Presenting" check into it or drop it;
   add a deferred-flush case (Flush while a demuxer read is pending).
6. Risks: add "seek never finishes if Presenting never arrives". The concrete case is EOS after
   a seek to the end; the URL player "not ready" drop is not reachable from Chromium (REPORT B10).
   Offer the kill switch (d3) only if a reviewer asks: it brings back the flag #10105 removed.
7. Section 2: cite FlingingRenderer (`content/browser/media/flinging_renderer.cc:76-94`).
8. Since #6178 and #10105 came from one author, plan a conversation with them, not just a commit.
   First read the PR #10105 discussion (read-only, e.g. `gh pr view 10105 -R youtube/cobalt
   --comments`) for the experiment context.
9. Minor: "two processes" → "two threads (one process on tvOS)"; file the null
   `player_bridge_` Flush hang as its own bug. Keep `-j50` (row 8).
10. Before anything goes upstream, reword or remove the `Refs: seek-investigation-20261209/...`
    trailers already on `b67c12d397842`, `706b91b7be800` and `d6c0ecd7cfd7a` (VERIFIED present;
    `7d6796801b4fa` has none). Same objection as row 7.

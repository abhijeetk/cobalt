# Issue 1 (and 2): StarboardRenderer::Flush reports BUFFERING_HAVE_NOTHING

- Date: 2026-12-10.
- Branch: `wip/issue-1-starboard-renderer-flush-no-have-nothing`, HEAD `d6c0ecd7cfd7a` (same commit as
  `wip/issue-4-tvos-url-player-nonblocking-getinfo`, checked with `git rev-parse`).
- Line numbers are for HEAD, read with `git show HEAD:<path>`. The working tree still has the
  uncommitted `[ABHIJEET][SEEK]` tracing in 10 files. I added no code, no tracing and no tests.
- Scratch files for this document: `/private/tmp/claude-501/s/861199886679/scratchpad/issue1/`
  (`early.py`, `waiting.py`, `run_media_unittests.sh`, build and test logs).
- Status words: VERIFIED (code at HEAD, a log line, or a run I did), UNVERIFIED (not confirmed).
  Section 9 lists every UNVERIFIED item.
- Revised 2026-12-10 after `ISSUE-1-FLUSH-PLAN-REVIEW.md` and `ISSUE-1-FLUSH-PLAN-REVIEW-01.md`.
  Section 10 lists what changed.
- Branch base (owner decision): the work stays on this branch, stacked on four unlanded tvOS commits:
  - `7d6796801b4fa`, PR 14549 (superseded seeks);
  - `b67c12d397842`, `706b91b7be800` and `d6c0ecd7cfd7a` (non-blocking GetInfo).

  All URL player results in this plan, before and after the fix, include them. Without
  `7d6796801b4fa`, a relabelled Presenting from a cancelled seek could still end a URL seek early.
  So the URL player results depend on PR 14549 landing first. On `main` alone they would have to be
  measured again.

## 1. Problem and evidence

### 1.1 What the code does

`StarboardRenderer::Flush` (`media/starboard/starboard_renderer.cc:420-453`):

- calls `player_bridge_->PrepareForSeek()` (`:433`);
- if `buffering_state_` is not HAVE_NOTHING, sets it to HAVE_NOTHING and posts
  `OnBufferingStateChange(HAVE_NOTHING)` (`:437-443`), which calls
  `client_->OnBufferingStateChange` (`:1549-1552`);
- then runs `flush_cb` synchronously, or defers it while a demuxer read is in flight (`:447-452`).

The posted task runs after `flush_cb`, so the mojo Flush reply is sent first and the HAVE_NOTHING
follows. On the renderer side the Flush reply starts three more posted hops before `OnSeekDone`
reaches the main thread (REPORT A5), while the HAVE_NOTHING needs one hop. Nothing orders the two
(REPORT issue 2). VERIFIED by code read in REPORT A5 and by both orders in the logs.

On the main thread, WMPI drops every buffering change while `PipelineController::IsPendingSeek()`
is true (`third_party/blink/renderer/platform/media/web_media_player_impl.cc:2299`). The flag is
cleared just before `seeked_cb_` runs (`media/filters/pipeline_controller.cc:345-348`). After
that, a HAVE_NOTHING sets readyState 2 (`web_media_player_impl.cc:2382-2383`), and
`HTMLMediaElement::SetReadyState`, still seeking, fires `waiting` (`html_media_element.cc:2323-2324`)
and calls `FinishSeek()` (`:2327-2328`), which queues `seeked` (`:2684-2700`). VERIFIED (code).

### 1.2 Measured at the current HEAD

From the existing `wip-*` logs, which were recorded on this exact commit with the tracing
(GETINFO-FIX-REBASE.md section 1). Counts over the `single`, `double` and `triple` page logs:

| Metric (grep) | Simulator (`runs/wip-sim-*`) | Apple TV (`runs/wip-device-*`) |
|---|---|---|
| `FinishSeek -> queue seeked ready_state=2` | 21 of 63 | 9 of 56 |
| `WMPI::OnBufferingStateChange HANDLED state=0` | 21 | 9 |
| `WMPI::OnBufferingStateChange IGNORED (IsPendingSeek) state=0` | 33 | 44 |
| `StarboardRenderer::OnBufferingStateChange (posted task runs) state=0` | 54 (= 21 + 33) | 53 (= 9 + 44) |
| page `event seeked ... readyState=2` (TL lines) | 14 of 36 | 4 of 29 |

Every early `seeked` matches exactly one handled flush HAVE_NOTHING. VERIFIED by pairing, not
only by counts: in each log, every `HANDLED state=0` is followed by
`FinishSeek -> queue seeked ready_state=2` before any other `FinishSeek` (21/21 sim, 9/9 device).
There is no readyState-2 `seeked` without a handled HAVE_NOTHING.

Timing of the early `seeked` (`early.py`, ms from `WMPI::Seek` to the early `FinishSeek`, and to the
next AVPlayer `completion finished=1`):

- Simulator: early `seeked` 1.4-9.5 ms after the seek; AVPlayer done 80-124 ms after it.
- Apple TV: early `seeked` 3.1-13.8 ms after the seek; AVPlayer done 245-6,510 ms after it.
- The REPORT's YouTube log has `seeked` at 19 ms against 872 ms for AVPlayer (REPORT A2).
  An earlier figure of "about 50 ms on the Apple TV" does not match these logs; the measured gap
  is 3-14 ms from `WMPI::Seek`.

Side effect on events (`waiting.py`, per seek, `waiting` events between `seeking` and `seeked`):

| | seeked at readyState 2 | seeked at readyState 3 |
|---|---|---|
| Simulator | 14 seeks, 2 `waiting` each | 15 seeks with 0, 7 with 1 |
| Apple TV | 4 seeks, 2 `waiting` each | 17 seeks with 0, 8 with 1 |

The first `waiting` comes from `DoSeek` dropping readyState to 1 (`web_media_player_impl.cc:1121`)
while `PotentiallyPlaying()` is true (it only needs readyState >= 1, `html_media_element.cc:4025-4029`).
The second comes from the flush HAVE_NOTHING moving readyState 1 to 2 while still seeking
(`html_media_element.cc:2323-2324`). VERIFIED (code and logs).

Issue 1 affects the non-URL path too by code read: Flush is the same code, and the race depends
on how fast `Demuxer::Seek` completes. `ChunkDemuxer::Seek` completes at once when the target is
buffered (`media/filters/chunk_demuxer.cc:600-608`). Not run (UNVERIFIED by run).

### 1.3 How the flush HAVE_NOTHING got there

- `8f40ac4c833d2` (#6178, Jul 2025) added the HAVE_NOTHING post behind
  `kCobaltReportBufferingStateDuringFlush`, `FEATURE_DISABLED_BY_DEFAULT`. Before this commit Flush
  did not report any buffering state. The PR states its aim as making `OnBufferingStateChange()`
  usable "to report buffering is empty when there is a audio/video underflow" (Issue: 307362589).
  It does not name reporting on flush as a goal.
- `b1fba746b9ff1` (#9490, Mar 2026) added the H5vcc setting `Media.ReportBufferingStateDuringFlush`
  for an experiment on 26.android, the non-URL SbPlayer path (Issue: 492224356).
- `a2619bd803102` (#10105, Apr 2026) removed the flag and made the post unconditional
  (Issue: 492224356). It was cherry-picked to 27.lts as `2d261c53da980`. Its message says
  "Experiment results indicate that reporting the buffering state during flush operations has
  a neutral impact ... aligning Cobalt with Chromium's default implementation".
  - Section 2 shows the alignment claim is wrong: no Chromium Renderer reports HAVE_NOTHING to the
    pipeline on flush.
  - The PR thread (read-only) has no experiment data, metrics or seek analysis. The only comments
    are an automated review bot and an approval without a comment. So "neutral impact" cannot be
    checked here. The harm is a race that hits only some seeks while `currentTime` stays correct, so
    an aggregate playback metric could miss it (inference).
- #6178, #9490 and #10105 have the same author. A conversation with them is planned before the change
  is sent (section 6).
- So from the first StarboardRenderer until Apr 2026 the default build did not send it. The
  pattern matches `VideoRendererImpl::Flush` (`media/renderers/video_renderer_impl.cc:109-115`), but
  as section 2 shows, Chromium's pipeline never sees that message. VERIFIED (git history).
  Whether a server-side experiment enabled the flag on some devices before #10105 is UNVERIFIED.

## 2. The Chromium contract

- `media::Renderer::Flush` is documented only as "Discards any buffered data, executing |flush_cb|
  when completed" (`media/base/renderer.h:100-101`). `RendererClient::OnBufferingStateChange` says
  only "Executed when buffering state is changed" (`media/base/renderer_client.h:39-42`). Neither
  asks for a HAVE_NOTHING on flush.
- `RendererImpl` (the reference Renderer):
  - `Flush` sets `STATE_FLUSHING` and flushes the sub-renderers (`renderer_impl.cc:225-250`,
    `:516-595`). It never calls `client_->OnBufferingStateChange`.
  - The sub-renderers do post HAVE_NOTHING on flush (`video_renderer_impl.cc:109-115`; audio via
    `SetBufferingState_Locked(BUFFERING_HAVE_NOTHING)`, `audio_renderer_impl.cc:339`).
    `RendererImpl::OnBufferingStateChange` absorbs them: `WaitingForEnoughData()` returns false when
    `state_ != STATE_PLAYING` (`:812-815`), so neither the "underflowed" branch (`:793-797`) nor the
    "prerolled" branch (`:800-808`) runs. The flush DCHECKs even expect the sub-renderer to be at
    HAVE_NOTHING already (`:558`, `:591`).
  - After `StartPlayingFrom`, `state_` is `STATE_PLAYING` and both sub-renderers are at HAVE_NOTHING,
    so `WaitingForEnoughData()` is true. The first HAVE_ENOUGH from the sub-renderers takes the
    "prerolled" branch and reports HAVE_ENOUGH (`:800-808`). The pipeline sees HAVE_ENOUGH after a
    seek with no HAVE_NOTHING before it.
- `PipelineImpl` keeps no buffering state. `RendererWrapper::Seek` runs `Renderer::Flush` then
  `Demuxer::Seek` (`media/base/pipeline_impl.cc:397-434`), `CompleteSeek` calls `StartPlayingFrom`
  and posts `OnSeekDone` (`:1060-1087`), and `RendererWrapper::OnBufferingStateChange` just posts the
  value to main (`:932-940`, `:1655-1662`). `Renderer::Flush` has no other caller in the pipeline
  (`grep Flush` gives only `:421-424`). The pipeline unit test models the same contract:
  `ExpectSeek` has `OnFlush` with no buffering change and `StartPlayingFrom` followed by HAVE_ENOUGH
  (`media/base/pipeline_impl_unittest.cc:267-283`).
- WMPI expects the seek to end with HAVE_ENOUGH: `OnPipelineSeeked` sets
  `should_notify_time_changed_` (`web_media_player_impl.cc:1832-1833`), and `TimeChanged()` is called
  only on HAVE_ENOUGH (`:2344-2348`). A HAVE_NOTHING after `OnPipelineSeeked` is treated as an
  underflow (`:2366-2383`).
- Other remote renderers:
  - `MediaFoundationRenderer::Flush` pauses, flushes the source and runs `flush_cb`
    (`media/renderers/win/media_foundation_renderer.cc:559-570`). It reports HAVE_NOTHING only from
    `OnWaiting` (`:996-1001`), that is a real media engine stall.
  - `CastRenderer::Flush` forwards to `MediaPipelineImpl::Flush` (`chromecast/media/service/cast_renderer.cc:320-324`),
    which resets the buffering controller without notifying (`chromecast/media/cma/pipeline/media_pipeline_impl.cc:269-296`;
    `BufferingController::Reset`, `chromecast/media/cma/base/buffering_controller.cc:122-130`).
    `StartPlayingFrom` sets `waiting_for_first_have_enough_data_` (`media_pipeline_impl.cc:243`),
    which suppresses HAVE_NOTHING until the first HAVE_ENOUGH (`:390-406`).
  - `CourierRenderer::Flush` (`media/remoting/courier_renderer.cc:158-188`) does not report a
    buffering state.
  - `FlingingRenderer::Flush` is a no-op that only runs `flush_cb`
    (`content/browser/media/flinging_renderer.cc:76-80`). Its `StartPlayingFrom` reports
    HAVE_ENOUGH, with the comment that without it "WMPI will never get back to
    BUFFERING_HAVE_ENOUGH. This prevents Blink from getting the appropriate seek completion
    signals" (`:82-94`). This is the same contract: a seek ends on HAVE_ENOUGH, with no HAVE_NOTHING
    on flush.
  - The Android `MediaPlayerRenderer` is not in this tree (`find` returns nothing), so I could not
    check it (UNVERIFIED).

None of these send HAVE_NOTHING to the pipeline on flush. Cobalt's StarboardRenderer is the only
Renderer in the tree that does. VERIFIED for the renderers listed.

## 3. Who depends on the flush HAVE_NOTHING

| Consumer | What it does with it | Depends on it? |
|---|---|---|
| `StarboardRenderer::buffering_state_` | Set in the constructor (`:196`), Flush (`:438`), Presenting (`:1302`). Read by the `StartPlayingFrom` DCHECK (`:457`) and by `GetMediaTime`, which reports `seek_time_` while HAVE_NOTHING (`:581-593`, added by `0fa407815e889`, #13721). | Needs the local assignment, not the client message. |
| `StarboardRenderer::OnPlayerStatus` | Prerolling is ignored (`:1299-1300`); Presenting sets HAVE_ENOUGH and posts it with no check of the previous state (`:1301-1306`). | No. HAVE_ENOUGH after a seek does not need a HAVE_NOTHING before it. |
| `StarboardRendererWrapper` (`ProxyRendererClient`) | Forwards (`media/mojo/services/starboard/starboard_renderer_wrapper.cc:164-167`); `Flush` forwards (`:308-311`). The bypass bridge carries only time and statistics (`starboard_renderer_client.cc:434-441`). | No. |
| `MojoRendererService` | Forwards on the associated client (`media/mojo/services/mojo_renderer_service.cc:192-197`). | No. |
| `MojoRenderer` | Forwards (`media/mojo/clients/mojo_renderer.cc:212-217`). | No. |
| `StarboardRendererClient` | Forwards on the media thread (`media/mojo/clients/starboard/starboard_renderer_client.cc:167-172`). | No. |
| `PipelineImpl` | Posts to main and forwards (`pipeline_impl.cc:932-940`, `:1655-1662`). | No. |
| WMPI | Dropped while a seek is pending (`:2299`). Otherwise readyState 2 (`:2383`). The underflow metrics need readyState 4 and `!seeking_` (`:2371-2379`), which is never true right after `DoSeek`. | No. It is the source of issue 1. |
| HTMLMediaElement | readyState 2 while seeking fires `waiting` and `FinishSeek` (`html_media_element.cc:2318-2329`). | No. The seek `waiting` already comes from `DoSeek` (`web_media_player_impl.cc:1121`). |
| Cobalt code | `git grep BUFFERING_HAVE_NOTHING\|OnBufferingStateChange` in `cobalt/`, `starboard/`, `media/starboard/` and the Starboard mojo dirs finds only the forwarding code above. | No. |
| Tests | No test expects HAVE_NOTHING after `Flush`. `GetMediaTimeReportsSeekTimeAfterBackwardSeek` accepts any number of buffering calls (`media/starboard/starboard_renderer_unittest.cc:569-570`). No WMPI test uses HAVE_NOTHING (`web_media_player_impl_unittest.cc`, 0 matches). | No. |

Two more facts make the message removable:

- It is already dropped by WMPI in most seeks: 33 of 54 on the simulator and 44 of 53 on the
  Apple TV (section 1.2). Those seeks finish on HAVE_ENOUGH alone.
- It is not sent at all when Flush finds `buffering_state_` already at HAVE_NOTHING (`:437`), for
  example a seek during a seek. Those seeks also finish on HAVE_ENOUGH alone.

The non-URL path reports HAVE_ENOUGH after a seek the same way as the URL player: SbPlayer reports
`kSbPlayerStatePresenting` for the new ticket, `SbPlayerBridge::OnPlayerStatus` drops other tickets
(`media/starboard/sbplayer_bridge.cc:1232-1234`), and `StarboardRenderer::OnPlayerStatus` posts
HAVE_ENOUGH (`:1301-1306`). There is no dependency on a preceding HAVE_NOTHING. VERIFIED (code).

## 4. Options

| | (a) Set `buffering_state_` only | (b) Send HAVE_NOTHING synchronously before `flush_cb` | (c) Fix in WMPI or the pipeline | (d1) Cancel stale posted buffering tasks on Flush |
|---|---|---|---|---|
| Change | Remove the `PostTask` at `:439-442`, keep `buffering_state_ = BUFFERING_HAVE_NOTHING`. | Call `client_->OnBufferingStateChange(HAVE_NOTHING)` directly at `:439`. | For example ignore HAVE_NOTHING until the first HAVE_ENOUGH after a seek. | Bind buffering posts to a second `WeakPtrFactory` that `Flush` invalidates (as `VideoRendererImpl` does with `cancel_on_flush_weak_factory_`, `video_renderer_impl.cc:124`). |
| URL player | `seeked` waits for Presenting of the latest ticket. | Same result, see the race row. | Same result for this case. | Not a fix for issue 1. |
| SbPlayer path | `seeked` waits for Presenting after preroll. | Same. | Same. | Same. |
| `GetMediaTime` | Unchanged: `buffering_state_` is still HAVE_NOTHING from Flush to Presenting. | Unchanged. | Unchanged. | Unchanged. |
| `waiting` / readyState | One `waiting` per seek while playing (from `DoSeek`), readyState 1 then 3/4. The second `waiting` and the readyState 2 step go away. | Same, since WMPI drops it. | Same if done right. | None. |
| Race (issue 2) | Gone: nothing to race. | Ordered: the client interface is associated, so the message shares the pipe with the Flush reply and is FIFO with it (`mojo_renderer_service.h:130`, `mojo_renderer.h:147`, `media/mojo/mojom/renderer.mojom:25`, `mojo/public/tools/bindings/README.md:695-698`). It then reaches main before `OnSeekDone` and is always dropped at `web_media_player_impl.cc:2299`. | Hidden, not removed. | Not addressed. |
| Upstream alignment | Matches `RendererImpl`, MF, Cast, Courier. | Still sends a message no Chromium Renderer sends; its only effect is to be dropped. Correctness then rests on three ordering properties across two threads (one process on tvOS). | Changes shared Chromium code that is correct for every Chromium renderer; would also hide a real underflow right after a seek. Wrong layer. | Matches `VideoRendererImpl`. |
| Risk to other platforms | Low. It restores the default from before Apr 2026 (section 1.3). | Low, but extra coupling. | Medium; affects all Blink media. | Low. |

Rejected variant (d2): post the HAVE_NOTHING from `StartPlayingFrom` instead. `StartPlayingFrom` is
sent from `CompleteSeek` just before `OnSeekDone` is posted (`pipeline_impl.cc:1075-1087`), so the
HAVE_NOTHING would land after `OnPipelineSeeked` in most cases and make issue 1 deterministic.

Optional variant (d3): bring back `kCobaltReportBufferingStateDuringFlush`, default disabled, as a
kill switch. Offer it only if a reviewer asks for one: it brings back the flag that #10105 removed,
and the plain fix is one line.

### Recommendation

Option (a). It fixes the problem at the layer that creates it (StarboardRenderer, which acts as the
pipeline's Renderer and should behave like `RendererImpl`), removes the race instead of ordering it,
keeps the `GetMediaTime` override, and needs no change in Chromium code. It restores the default
from before #10105. (d1) is a separate hardening for the theoretical stale HAVE_ENOUGH in REPORT
D14 (not observed, 172/172) and should not be bundled with this fix.

The original underflow goal of #6178 (issue 307362589) stays a separate change: report HAVE_NOTHING
only while playing, as `RendererImpl` does (`renderer_impl.cc:793-797` with `WaitingForEnoughData`).
That is the issue 9 work (section 5), not part of this fix.

## 5. Interaction with the branch and other issues

- PR 14549 (`7d6796801b4fa`, issue 3): it stops the relabelled Presenting. With (a), `seeked` then
  depends only on the Presenting of the latest ticket, which is what PR 14549 makes correct. The two
  fixes are complementary. No code overlap (PR 14549 touches only `application_player.mm` and nplb).
- Non-blocking GetInfo (`b67c12d397842`, `706b91b7be800`, `d6c0ecd7cfd7a`): GetInfo reports the seek
  target until the completion. `GetMediaTime` still overrides with `seek_time_` while
  `buffering_state_` is HAVE_NOTHING. (a) keeps that state, so no interaction. If someone removed the
  assignment too, `GetMediaTimeReportsSeekTimeAfterBackwardSeek` would fail.
- Seek to the end with end of stream. `HTMLMediaElement::TimeChanged` finishes a seek only if
  `ready_state_ >= kHaveCurrentData` (`html_media_element.cc:3858-3860`), and readyState is 1 after
  `DoSeek`. If a port reports EndOfStream after a seek without a Presenting, the seek would stay open
  with (a). Today the flush HAVE_NOTHING (readyState 2) can rescue it when the race goes "late".
  This is the concrete remaining risk. Whether any port or AVPlayer does this is UNVERIFIED; it is a
  verification gate (section 7).
- A dropped URL seek (`application_player.mm:653-664`, "not ready to play") never reports
  Presenting. Chromium cannot reach it: `StartPlayingFrom` runs only after Initialized (REPORT B10),
  and GETINFO-FIX-REBASE section 8 found the "not ready to play" drop never reached. This is REPORT
  issue 7. It is listed for completeness, not as an expected case.
- Suspended bridge: `PrepareForSeek` and `Seek` do nothing in `kSuspended` (`sbplayer_bridge.cc:492-494`,
  `:511-514`), so no Presenting. The only way in is `OnConcealFallbackSuspend`, which also reports
  `PIPELINE_ERROR_ABORT` (`starboard_renderer.cc:1434-1444`), so the seek ends with an error, not a hang.
- Issue 9 (stalls ignored): a fix would report HAVE_NOTHING on a Prerolling during playback. The URL
  player reports Prerolling at the start of every seek (`application_player.mm:666`). Because (a)
  keeps `buffering_state_` at HAVE_NOTHING from Flush, an issue 9 fix can use
  `buffering_state_ == BUFFERING_HAVE_ENOUGH` as the "this is a stall, not a seek" test, and the
  seek Prerolling will not bring issue 1 back. The `GetMediaTime` comment at `:588-590` already says
  the seek-time override has to be revisited for that fix.
- Start lag after a seek (GETINFO-FIX-REBASE section 5, 1-2 s with time stuck at the target after
  Presenting): it happens after Presenting, so (a) does not change it. What changes is that the
  early-`seeked` runs no longer get `seeked` before Presenting. The page will report a longer
  `seekMs` for those runs (the AVPlayer seek latency, up to 6.5 s on the device, below the page's
  10 s `SEEKED_TIMEOUT_MS`). The start-lag failures ("frozen N ms after seeked while ready") are
  expected to stay.

## 6. Implementation plan

One commit, on this branch. The tests are written first, built and run to see them fail, then the fix
is applied.

Before sending the change:

- Talk with the author of #6178 and #10105: which metrics the experiment used, and whether it covered
  seek timing.
- Reopen b/492224356 or file a new bug that links to it.

### Commit 1: `media: Do not report BUFFERING_HAVE_NOTHING from StarboardRenderer::Flush()`

Files: `media/starboard/starboard_renderer.cc`, `media/starboard/starboard_renderer_unittest.cc`.

Step 1, tests (in `starboard_renderer_unittest.cc`, after `GetMediaTimeReportsSeekTimeAfterBackwardSeek`).
The fixture already has what is needed: `NiceMock<MockRendererClient> renderer_client_`, a
`StrictMock<MockSbPlayerInterface>` with a default `SetPlaybackRate` expectation
(`mock_sbplayer_interface.cc:44-46`), `StartPlayback()` and a single-thread `TaskEnvironment`
(`starboard_renderer_unittest.cc:91-312`).

Two tests:

- Test 1 covers the whole seek. The earlier second test (`SeekReportsOnlyHaveEnoughWhenPresenting`) is
  merged into it: it failed only for the same reason, and its media-time part repeated
  `GetMediaTimeReportsSeekTimeAfterBackwardSeek` (`starboard_renderer_unittest.cc:552-599`).
- Test 2 is new and covers a Flush deferred by an in-flight demuxer read (`pending_flush_cb_`,
  `starboard_renderer.cc:446-448`, completed at `:1020-1033`). That is the only other way `Flush`
  completes.

```cpp
// Like RendererImpl, Flush() does not report BUFFERING_HAVE_NOTHING to the
// client. The pipeline ends a seek on the next BUFFERING_HAVE_ENOUGH, which
// comes when the SbPlayer presents. A HAVE_NOTHING arriving after the pipeline
// seek completes would end the seek in Blink at HAVE_CURRENT_DATA.
TEST_F(StarboardRendererTest, SeekReportsOnlyHaveEnoughWhenPresenting) {
  SbPlayer player = InitializeWithAudioAndVideo();
  StartPlayback(player);
  EXPECT_CALL(renderer_client_,
              OnBufferingStateChange(BUFFERING_HAVE_ENOUGH, _));
  player_status_cb_(player, context_, kSbPlayerStatePresenting, seek_ticket_);
  task_environment_.RunUntilIdle();
  testing::Mock::VerifyAndClearExpectations(&renderer_client_);

  // Flush and seek: no buffering change until the SbPlayer presents.
  EXPECT_CALL(mock_sbplayer_interface_, Seek(player, base::Seconds(20), _))
      .WillOnce(SaveArg<2>(&seek_ticket_));
  EXPECT_CALL(renderer_client_, OnBufferingStateChange(_, _)).Times(0);
  base::MockOnceClosure flush_cb;
  EXPECT_CALL(flush_cb, Run());
  renderer_->Flush(flush_cb.Get());
  renderer_->StartPlayingFrom(base::Seconds(20));
  task_environment_.RunUntilIdle();
  testing::Mock::VerifyAndClearExpectations(&renderer_client_);

  // Then exactly one HAVE_ENOUGH.
  EXPECT_CALL(renderer_client_,
              OnBufferingStateChange(BUFFERING_HAVE_ENOUGH, _)).Times(1);
  player_status_cb_(player, context_, kSbPlayerStatePresenting, seek_ticket_);
  task_environment_.RunUntilIdle();
}

// A Flush() deferred by an in-flight demuxer read does not report
// BUFFERING_HAVE_NOTHING either, and runs |flush_cb| once the read completes.
TEST_F(StarboardRendererTest, DeferredFlushDoesNotReportBufferingStateChange) {
  // Set up playback with a pending Demuxer::Read() so that Flush() stores
  // |pending_flush_cb_|, then complete the read. How to hold a read in flight
  // with the existing mocks is to be worked out (UNVERIFIED).
}
```

The Flush code has no URL-player branch, so the non-URL tests cover both paths. A URL-player copy
under `BUILDFLAG(IS_IOS_TVOS)` with `InitializeUrlPlayer()` is optional; it would need extra mock
expectations for `OnUrlPlayerInitialized` and `OnUrlPlayerPresenting` (UNVERIFIED which).
The exact mock expectations above (for example whether `GetInfo` or other calls are needed after
Presenting) are written from the fixture but were not compiled (UNVERIFIED). If test 2 cannot be
written with the existing mocks, report that instead of adding a new mock just for it.

Step 2, build and run (simulator; target and bundle verified, see section 7.1):

```
ninja -C out/tvos-arm64-simulator_qa media_unittests -j14 > <scratch>/build-c1-test.log 2>&1
/private/tmp/claude-501/s/861199886679/scratchpad/issue1/run_media_unittests.sh c1-red \
  'StarboardRendererTest.*'
```

Expected failure before the fix (predicted from gmock, text UNVERIFIED; gmock prints the unscoped
enums as integers, HAVE_NOTHING = 0 and REASON_UNKNOWN = 0, `media/base/buffering_state.h:14-36`):

```
[ RUN      ] StarboardRendererTest.SeekReportsOnlyHaveEnoughWhenPresenting
...starboard_renderer_unittest.cc:NNN: Failure
Mock function called more times than expected - returning directly.
    Function call: OnBufferingStateChange(0, 0)
         Expected: to be never called
           Actual: called once - over-saturated and active
[  FAILED  ] StarboardRendererTest.SeekReportsOnlyHaveEnoughWhenPresenting
[  FAILED  ] StarboardRendererTest.DeferredFlushDoesNotReportBufferingStateChange
```

Step 3, the fix in `StarboardRenderer::Flush` (`:437-443`):

```cpp
  // Like RendererImpl, do not report BUFFERING_HAVE_NOTHING to the client on
  // Flush(): the pipeline ends a seek on the next BUFFERING_HAVE_ENOUGH, and a
  // HAVE_NOTHING arriving after the pipeline seek completes would end the seek
  // in Blink at HAVE_CURRENT_DATA, before the SbPlayer presents. The state is
  // kept so that GetMediaTime() reports |seek_time_| until then.
  buffering_state_ = BUFFERING_HAVE_NOTHING;
```

Step 4, rebuild, rerun `StarboardRendererTest.*:StarboardRendererWrapperTest.*:StarboardRendererClientTest.*:PipelineImplTest.Seek*:PipelineImplTest.Underflow`.
Pass: 64 existing tests plus the 2 new ones.

Step 5, run `StarboardRendererTest.*` with DCHECKs on, so that the `StartPlayingFrom` DCHECK
(`:457`) is exercised. Both QA builds have `dcheck_always_on = false` (section 7.1). This needs a
DCHECK-on build (Linux, or a debug tvOS build). Creating a new build config needs the owner's
permission; ask before doing it.

Commit message points. The message must be self-contained for an upstream reader: no local file
paths and no `Refs:` to the investigation folder.

- The problem: a HAVE_NOTHING posted on Flush can reach Blink after the pipeline seek completes, so
  `seeked` fires at HAVE_CURRENT_DATA before the SbPlayer presents. Whether it does depends on a race.
- The contract: `RendererImpl` absorbs flush HAVE_NOTHING (`WaitingForEnoughData`) and
  `RendererImpl::Flush` reports none. `FlingingRenderer::Flush` is a no-op that ends seeks on
  HAVE_ENOUGH.
- The history: the post was added default-off in #6178, enabled by #10105 to "align with
  Chromium", which it does not. This change restores the earlier default.
- Bug IDs: `Bug: 492224356` (the flush experiment), and reference 307362589 (the underflow goal of
  #6178) so a reader can see the two are separate.
- No co-author line (user memory).

### Optional follow-up (separate PR): cancel stale buffering posts on Flush (d1)

Test first: report Presenting, then call `Flush` before `RunUntilIdle()`, and expect no
HAVE_ENOUGH delivered. Fix: a `cancel_on_flush_weak_factory_` for the two buffering posts
(`:439-442` goes away with commit 1; `:1303-1306` remains). Not needed for issue 1.

## 7. Verification plan

### 7.1 Targets and test bundles (VERIFIED)

- `media/starboard/BUILD.gn:116-146`: `starboard_renderer_unittest.cc` is in
  `//media/starboard:unit_tests`, which `media_unittests` depends on when
  `is_cobalt && use_starboard_media` (`media/BUILD.gn:224-226`).
- `ninja -C out/tvos-arm64-simulator_qa -t query obj/media/starboard/unit_tests/starboard_renderer_unittest.o`
  lists `obj/media/media_unittests` as an output user.
- I built `media_unittests` for the simulator (517 steps, rc 0, `build-media_unittests.log`) and ran
  the filter above at HEAD with the tracing: `[  PASSED  ] 64 tests`
  (`media_unittests-baseline.log`). The URL-player tests ran, so `IS_IOS_TVOS` code is built.
- `media_unittests.app` and `nplb.app` share the bundle id `org.chromium.ost.chrome.unittests.dev`
  on the simulator. Installing one replaces the other. I reinstalled `nplb.app` after my run.
- Both QA builds have `dcheck_always_on = false`
  (`gn args out/tvos-arm64-{simulator,device}_qa --list=dcheck_always_on --short`). The simulator
  build also has `is_debug = false`. So the `StartPlayingFrom` DCHECK (`:457`) is not checked
  there; see commit 1, step 5.

### 7.2 Simulator

1. Build: `ninja -C out/tvos-arm64-simulator_qa cobalt nplb media_unittests -j14`.
2. Unit tests as in commit 1, step 4.
3. nplb, no change expected: `impl/run_nplb.sh issue1 'SbUrlPlayer*:SbPlayer*Seek*:SbPlayerGetMediaTimeTest.*'`.
4. Page: `impl/measure.sh issue1` (copies to `runs/impl-issue1-*.log`), keeping the tracing.

Pass criteria. The page-level metrics come first, because they do not depend on the uncommitted
`[ABHIJEET][SEEK]` tracing and an upstream reviewer can reproduce them. The tracing counts are
supporting evidence for local runs only.

| Metric | Baseline (`wip-sim`) | Pass |
|---|---|---|
| `FinishSeek -> queue seeked ready_state=2` | 21 of 63 | 0 |
| `HANDLED state=0` | 21 | 0 |
| `IGNORED (IsPendingSeek) state=0` | 33 | 0 |
| `OnBufferingStateChange (posted task runs) state=0` | 54 | 0 |
| `waiting` per seek (`waiting.py`) | 2 for early seeks | at most 1 |
| page `event seeked` with `readyState=2` (primary) | 14 | 0 |
| page `seekMs` (primary) | early runs 1-10 ms | close to the AVPlayer seek latency |
| Page result | 27 of 27 PASS (REBASE) | no new failure kind; `seekMs` may rise to the AVPlayer seek latency |
| destroy and pauseplay probes | as in REBASE | unchanged |

Additional gates:

- **Seek to the end:** `currentTime = duration`, and a seek a fraction of a second before the end.
  Pass: the element leaves `seeking` (`seeked` or `ended`) and does not stay open. This covers the
  EOS-after-seek risk in section 5.
- **Seek while paused:** pass when the seek ends through Presenting (HAVE_ENOUGH), with readyState
  3 or more at `seeked`.
- Whether the test page already has cases for these two is UNVERIFIED. If it does not, add them to
  the test page, not to Cobalt code.

### 7.3 Apple TV

Build `ninja -C out/tvos-arm64-device_qa cobalt nplb media_unittests -j50`, then
`impl-device/measure_dev.sh issue1` and `impl-device/run_nplb_dev.sh`. Same metrics against
`wip-device`: 9 to 0 early `seeked`, 9 to 0 HANDLED, 44 to 0 IGNORED. The 3 start-lag failures of
REBASE section 5 may remain and are not a regression. Run the seek-to-end and seek-while-paused gates
of 7.2 on the device too. If the YouTube app is used, the check is the same `HANDLED state=0` and
`FinishSeek ready_state=2` count on seeks.

### 7.4 Non-URL path and other platforms (required before landing)

These are required gates, not follow-ups. The production YouTube path on tvOS and Android TV is
SbPlayer (non-URL), and the #9490 experiment ran there.

- tvOS non-URL (MSE): there is no MSE seek page in the test server root
  (`/Users/abhijeet/Desktop/upstream-v1/test-pages/hls-urlplayer`) or in `cobalt/` (only
  `splash.html` mentions MediaSource). A small MSE page that seeks inside the buffered range would
  show the race on this path before the fix and 0 early `seeked` after. Or use the YouTube app with
  the same tracing. Not done (UNVERIFIED).
- YouTube app on tvOS through SbPlayer: seeks with the tracing; pass is 0 handled flush HAVE_NOTHING
  and 0 readyState-2 `seeked`, and no stuck seeks.
- At least one Android TV build: a seek smoke test on the YouTube app. Expected: no change except
  that there is no HAVE_NOTHING on flush. Not run (UNVERIFIED).
- Linux and Android: run `media_unittests --gtest_filter=StarboardRendererTest.*` on the CI
  builders. Not run (UNVERIFIED).

## 8. Risks

- A path that never reports Presenting after a seek now leaves the element seeking until the next
  seek or an error. Today such a path is rescued only when the race goes "late". The concrete case
  is EOS after a seek to the end (section 5; gate in 7.2). The URL player "not ready to play" drop
  (issue 7) is not reachable from Chromium (REPORT B10). The suspended bridge ends with an error.
  If a reviewer asks for a safety net, the kill switch (d3) is the fallback. On the SbPlayer path, Presenting after a seek is part of the Starboard
  contract that nplb seek tests rely on (`starboard/nplb/player_test_fixture.cc:245-260`, `:337-342`).
- `seeked` comes later on the page, at the real platform seek time. That is the point of the fix,
  but apps that measured seek time will see larger numbers.
- The flag history suggests an experiment found reporting it "neutral". Its scope is known only as
  26.android through #9490; its metrics are not (UNVERIFIED, and the PR thread has no data). So the
  reverse change should also be neutral, but this is not proven.
- A stale HAVE_ENOUGH posted before a Flush can still be delivered after it (REPORT D14). Not
  observed; (d1) covers it.

## 9. UNVERIFIED items

1. Exact gmock failure text and the exact mock expectations in the new tests (not compiled). How
   to hold a demuxer read in flight for the deferred-flush test.
2. Whether any port or AVPlayer reports EndOfStream after a seek to the end without a Presenting.
3. Issue 1 on the non-URL (MSE) path by run, on tvOS or any other platform.
4. Whether a server-side experiment enabled `kCobaltReportBufferingStateDuringFlush` before #10105,
   and what metrics the #10105 experiment used. The PR thread has no data.
5. The Android `MediaPlayerRenderer` flush behaviour (not in this tree).
6. Whether the URL player "not ready to play" seek drop is reachable after Initialized.
7. Why the page timeline (TL) lines cover fewer seeks than the tracing (36 vs 63 on the simulator);
   probably only the measured seeks are dumped.
8. Results on Linux, Android and the YouTube app.
9. Behaviour with DCHECKs on (needs a DCHECK-on build).
10. Whether the test page has seek-to-end and seek-while-paused cases.

## 10. Changes after review

From `ISSUE-1-FLUSH-PLAN-REVIEW.md` (revised) and `ISSUE-1-FLUSH-PLAN-REVIEW-01.md`:

| Change | Where |
|---|---|
| Branch base: stays on this branch (owner decision); URL player results depend on PR 14549 landing first | Header |
| Early-`seeked` pairing verified by sequence, not only counts | 1.2 |
| The "about 50 ms" figure removed; it did not match the logs | 1.2, 9 |
| History: #9490, the 27.lts cherry-pick, the two bug IDs, #6178's underflow aim, PR #10105 thread read | 1.3 |
| FlingingRenderer cited as a precedent | 2 |
| "two processes" corrected to "two threads (one process on tvOS)" | 4 |
| Kill switch (d3) offered only if a reviewer asks | 4, 8 |
| Underflow-while-playing kept as a separate change (issue 9) | 4 |
| Concrete risk is EOS after a seek to the end; URL "not ready" drop marked unreachable | 5, 8 |
| Tests: second test merged into the first; deferred-flush test added | 6 |
| Commit message: no `Refs:` to local files; explain with code and history; bug IDs 492224356 and 307362589 | 6 |
| Talk to the #6178 / #10105 author; reopen or link b/492224356 | 6 |
| DCHECK-on run of `StarboardRendererTest.*` (needs owner permission for a new build config) | 6 step 5, 7.1 |
| Page-level metrics are primary; tracing counts are supporting | 7.2 |
| Seek-to-end and seek-while-paused gates | 7.2, 7.3 |
| Non-URL YouTube on tvOS and an Android TV build are required before landing | 7.4 |
| Device build stays `-j50` | 7.3 |

Out of scope, to handle separately:

- **Null `player_bridge_` in `Flush`:** it returns without running `flush_cb`
  (`starboard_renderer.cc:425-427`, REPORT issue 8). The pipeline seek would hang. File it as its
  own bug.
- **`Refs:` trailers:** before anything goes upstream, reword (for example to a bug ID) or remove
  the `Refs: seek-investigation-20261209/...` trailers on `b67c12d397842`, `706b91b7be800` and
  `d6c0ecd7cfd7a`.

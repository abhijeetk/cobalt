# Issue 1: implementation of the StarboardRenderer::Flush fix

- Date: 2026-12-10.
- Spec: `ISSUE-1-FLUSH-PLAN.md` (sections 6, 7 and 10), with `ISSUE-1-FLUSH-PLAN-REVIEW.md` and
  `ISSUE-1-FLUSH-PLAN-REVIEW-01.md`.
- Branch `wip/issue-1-starboard-renderer-flush-no-have-nothing`, on top of `d6c0ecd7cfd7a`
  (main `ae64fb7e1b852` plus the 4 tvOS commits, PR 14549 included). Nothing was pushed or posted.
- The uncommitted `[ABHIJEET][SEEK]` tracing is still in the working tree (10 files, unchanged)
  and is not in the commit. All builds and runs below include it, as in the `wip-*` baselines.
- Scratch files: `/private/tmp/claude-501/s/861199886679/scratchpad/issue1-impl/` (build logs,
  `red.log`, `green-{1,2,3}.log`, `fix.patch`, `metrics.py`). The scripts are also copied to
  `tools/scratchpad/`.
- Updated 2026-12-11: section 10 adds the follow-up checks (seek to the end, MSE on the non-URL
  path, YouTube and manual testing on the Apple TV). Section 9 is updated to match. Branch history:
  `BRANCHES.md`.

## 1. Commit

One commit, with the fix and its tests together, so that every commit builds and passes. A
test-only commit would fail (section 3) and break bisect. No other independently passing commit
came up: the deferred-flush test also fails before the fix, so it belongs with the fix.

| Hash | Subject | Files | Lines |
|---|---|---|---|
| `b448c4ea45fe7` | media: Do not report BUFFERING_HAVE_NOTHING from StarboardRenderer::Flush() | `media/starboard/starboard_renderer.cc` (+6 -7), `media/starboard/starboard_renderer_unittest.cc` (+68) | +74 -7 |

How it was staged: a patch against HEAD (HEAD files plus only the fix and test hunks) was applied
with `git apply --cached`. `git diff --cached | grep -c ABHIJEET` gave 0 before the commit. The
pre-commit hooks ran and passed (keep-sorted, whitespace, clang-format, cpplint and others). They
set the unstaged tracing aside in their own patch file and restored it afterwards. No co-author line.

Full message:

```
media: Do not report BUFFERING_HAVE_NOTHING from StarboardRenderer::Flush()

StarboardRenderer::Flush() posts OnBufferingStateChange(HAVE_NOTHING)
to the client. The posted task runs after |flush_cb|, so the Flush
reply and the HAVE_NOTHING race to the main thread. When the
HAVE_NOTHING arrives after the pipeline seek completes,
WebMediaPlayerImpl takes it as an underflow and sets readyState to
HAVE_CURRENT_DATA. HTMLMediaElement, still seeking, then fires a second
"waiting" and finishes the seek: "seeked" fires before the SbPlayer has
presented at the new position. On the tvOS URL player this happened in
about one seek in three, with "seeked" coming 1 to 14 ms after the seek
instead of when AVPlayer completed it.

No Chromium renderer reports HAVE_NOTHING to the pipeline on flush.
RendererImpl::Flush() reports nothing, and RendererImpl absorbs the
HAVE_NOTHING its sub-renderers post on flush, as WaitingForEnoughData()
is false unless it is playing. FlingingRenderer::Flush() is a no-op,
and its StartPlayingFrom() reports HAVE_ENOUGH so that Blink gets the
seek completion signal. The pipeline ends a seek on the next
HAVE_ENOUGH, which StarboardRenderer reports when the SbPlayer presents.

The post was added behind kCobaltReportBufferingStateDuringFlush,
disabled by default (#6178), and enabled unconditionally by #10105 to
align with Chromium's default implementation, which it does not.
This restores the earlier default. Keep setting |buffering_state_| to
HAVE_NOTHING, so that GetMediaTime() still reports the seek time until
the SbPlayer presents.

Reporting underflow while playing, the original goal of #6178
(b/307362589), is separate from flush and is not changed here.

Add tests for a flush followed by a seek, and for a flush deferred by an
in-flight demuxer read: neither reports a buffering state change until
the SbPlayer presents.

Bug: 492224356
```

The fix (`StarboardRenderer::Flush`):

```cpp
  // Like RendererImpl, do not report BUFFERING_HAVE_NOTHING to the client on
  // Flush(): the pipeline ends a seek on the next BUFFERING_HAVE_ENOUGH, and a
  // HAVE_NOTHING arriving after the pipeline seek completes would end the seek
  // in Blink at HAVE_CURRENT_DATA, before the SbPlayer presents. The state is
  // kept so that GetMediaTime() reports |seek_time_| until then.
  buffering_state_ = BUFFERING_HAVE_NOTHING;
```

It replaces the `if (buffering_state_ != BUFFERING_HAVE_NOTHING) { assign; PostTask(OnBufferingStateChange) }`
block. Checked in the code before the change:

- The `if` guard is dropped. Without the post it only skipped assigning the value the field
  already held, so a plain assignment is equivalent.
- `StarboardRenderer::OnBufferingStateChange` and `weak_factory_` are still used by the
  Presenting path (`OnPlayerStatus`, kSbPlayerStatePresenting), so nothing becomes unused.
- `buffering_state_` is still read by the `StartPlayingFrom` DCHECK and by `GetMediaTime`, which
  reports `seek_time_` while HAVE_NOTHING. Both keep working because the assignment stays.
  `GetMediaTimeReportsSeekTimeAfterBackwardSeek` and `GetMediaTimeReportsSeekTimeUntilPresenting`
  still pass.
- No other code in the renderer depended on the post (`grep buffering_state_|OnBufferingStateChange`).

## 2. Tests as committed

Added to `media/starboard/starboard_renderer_unittest.cc` after
`GetMediaTimeReportsSeekTimeAfterBackwardSeek`:

```cpp
// Like RendererImpl, Flush() does not report BUFFERING_HAVE_NOTHING to the
// client. The pipeline ends a seek on the next BUFFERING_HAVE_ENOUGH, which
// comes when the SbPlayer presents. A HAVE_NOTHING arriving after the pipeline
// seek completes would end the seek in Blink at HAVE_CURRENT_DATA.
TEST_F(StarboardRendererTest, SeekReportsOnlyHaveEnoughWhenPresenting) {
  SbPlayer player = InitializeWithAudioAndVideo();
  ASSERT_NO_FATAL_FAILURE(StartPlayback(player));
  EXPECT_CALL(renderer_client_,
              OnBufferingStateChange(BUFFERING_HAVE_ENOUGH,
                                     BUFFERING_CHANGE_REASON_UNKNOWN));
  player_status_cb_(player, context_, kSbPlayerStatePresenting, seek_ticket_);
  task_environment_.RunUntilIdle();
  testing::Mock::VerifyAndClearExpectations(&renderer_client_);

  // Flush and seek: no buffering state change until the SbPlayer presents.
  EXPECT_CALL(mock_sbplayer_interface_, Seek(player, base::Seconds(20), _))
      .WillOnce(SaveArg<2>(&seek_ticket_));
  EXPECT_CALL(renderer_client_, OnBufferingStateChange(_, _)).Times(0);
  base::MockOnceClosure flush_cb;
  EXPECT_CALL(flush_cb, Run());
  renderer_->Flush(flush_cb.Get());
  renderer_->StartPlayingFrom(base::Seconds(20));
  task_environment_.RunUntilIdle();
  testing::Mock::VerifyAndClearExpectations(&renderer_client_);

  EXPECT_CALL(renderer_client_,
              OnBufferingStateChange(BUFFERING_HAVE_ENOUGH,
                                     BUFFERING_CHANGE_REASON_UNKNOWN));
  player_status_cb_(player, context_, kSbPlayerStatePresenting, seek_ticket_);
  task_environment_.RunUntilIdle();
}

// A Flush() deferred by an in-flight demuxer read does not report
// BUFFERING_HAVE_NOTHING either, and runs |flush_cb| once the read completes.
TEST_F(StarboardRendererTest, DeferredFlushDoesNotReportBufferingStateChange) {
  SbPlayer player = InitializeWithAudioAndVideo();
  ASSERT_NO_FATAL_FAILURE(StartPlayback(player));
  EXPECT_CALL(renderer_client_,
              OnBufferingStateChange(BUFFERING_HAVE_ENOUGH,
                                     BUFFERING_CHANGE_REASON_UNKNOWN));
  player_status_cb_(player, context_, kSbPlayerStatePresenting, seek_ticket_);
  task_environment_.RunUntilIdle();
  testing::Mock::VerifyAndClearExpectations(&renderer_client_);

  // Have the renderer start a video read and hold it in flight.
  DemuxerStream::ReadCB read_cb;
  EXPECT_CALL(*streams_[1], OnRead(_))
      .WillOnce(
          Invoke([&](DemuxerStream::ReadCB& cb) { read_cb = std::move(cb); }));
  ASSERT_TRUE(decoder_status_cb_);
  decoder_status_cb_(player, context_, kSbMediaTypeVideo,
                     kSbPlayerDecoderStateNeedsData, seek_ticket_);
  task_environment_.RunUntilIdle();
  ASSERT_FALSE(read_cb.is_null());

  EXPECT_CALL(renderer_client_, OnBufferingStateChange(_, _)).Times(0);
  base::MockOnceClosure flush_cb;
  EXPECT_CALL(flush_cb, Run()).Times(0);
  renderer_->Flush(flush_cb.Get());
  task_environment_.RunUntilIdle();
  testing::Mock::VerifyAndClearExpectations(&flush_cb);

  // The demuxer aborts the read for the seek, which completes the flush.
  EXPECT_CALL(flush_cb, Run());
  std::move(read_cb).Run(DemuxerStream::kAborted, {});
  task_environment_.RunUntilIdle();
}
```

What each mock and helper is, checked against the code:

- `StartPlayback()` (fixture) reports Initialized and calls `StartPlayingFrom(0)`, saving the
  ticket from the mocked `SbPlayerSeek` into `seek_ticket_`.
- Presenting with `seek_ticket_` is accepted by `SbPlayerBridge::OnPlayerStatus`, because the
  bridge's `ticket_` changes only in `PrepareForSeek` and `Seek`.
- `Flush` calls `SbPlayerSetPlaybackRate`, which the mock allows by default
  (`mock_sbplayer_interface.cc`, `SetupDefaultExpectations`). `StartPlayingFrom(20 s)` calls
  `SbPlayerSeek`, which the test expects and whose ticket it saves.
- How the read is held in flight (deferred-flush test). `decoder_status_cb_` with
  kSbPlayerDecoderStateNeedsData reaches `StarboardRenderer::OnNeedData`, which sets
  `video_read_in_progress_` and calls `DemuxerStream::Read`. The `StrictMock<MockDemuxerStream>`
  `OnRead` expectation keeps the callback. This is the same pattern as the fixture's
  `WriteAndDeallocateSample()`, so no new mock was needed. A video read is used because audio
  reads have extra delay logic. `Flush` then stores `pending_flush_cb_`. Completing the read with
  `kAborted` goes through the `pending_flush_cb_` branch of `OnDemuxerStreamRead`, which runs
  `flush_cb`.
- Both tests report Presenting before the Flush. Without that, `buffering_state_` is already
  HAVE_NOTHING, the old guard skips the post, and the tests would pass without the fix. That would
  not be a logical failure.

## 3. Red run (before the fix)

Build `ninja -C out/tvos-arm64-simulator_qa media_unittests -j14`, rc 0. Filter: the two new tests.
Full log: `/private/tmp/claude-501/s/861199886679/scratchpad/issue1-impl/red.log`.

Verbatim excerpt (stack frames and unrelated INFO lines removed):

```
[ RUN      ] StarboardRendererTest.SeekReportsOnlyHaveEnoughWhenPresenting
../../media/starboard/starboard_renderer_unittest.cc:618: Failure
Mock function called more times than expected - returning directly.
    Function call: OnBufferingStateChange(0, 0)
         Expected: to be never called
           Actual: called once - over-saturated and active
[  FAILED  ] StarboardRendererTest.SeekReportsOnlyHaveEnoughWhenPresenting (8 ms)
[ RUN      ] StarboardRendererTest.DeferredFlushDoesNotReportBufferingStateChange
...
[INFO:media/starboard/starboard_renderer.cc:433] Flushing StarboardRenderer.
[INFO:media/starboard/starboard_renderer.cc:434] [ABHIJEET][SEEK] StarboardRenderer::Flush buffering_state=1 ...
[INFO:media/starboard/sbplayer_bridge.cc:500] [ABHIJEET][SEEK] SbPlayerBridge::PrepareForSeek ticket=4 ...
[INFO:media/starboard/starboard_renderer.cc:1561] [ABHIJEET][SEEK] StarboardRenderer::OnBufferingStateChange (posted task runs) state=0 current buffering_state_=0 ...
../../media/starboard/starboard_renderer_unittest.cc:656: Failure
Mock function called more times than expected - returning directly.
    Function call: OnBufferingStateChange(0, 0)
         Expected: to be never called
           Actual: called once - over-saturated and active
[  FAILED  ] StarboardRendererTest.DeferredFlushDoesNotReportBufferingStateChange (1 ms)
[  PASSED  ] 0 tests.
[  FAILED  ] 2 tests, listed below:
```

Why this is a logical failure:

- Lines 618 and 656 are the `EXPECT_CALL(renderer_client_, OnBufferingStateChange(_, _)).Times(0)`
  set just before `Flush`. The only violating call is `OnBufferingStateChange(0, 0)`, that is
  BUFFERING_HAVE_NOTHING with BUFFERING_CHANGE_REASON_UNKNOWN (`media/base/buffering_state.h`).
- The tracing shows its source: `Flush buffering_state=1` (HAVE_ENOUGH), then
  `OnBufferingStateChange (posted task runs) state=0`, the task Flush posted. In the first test it
  runs after `StartPlayingFrom -> bridge Seek 20 s`, which is the issue 1 ordering.
- No other expectation failed. The first HAVE_ENOUGH, the `Seek` call, `flush_cb` and the final
  HAVE_ENOUGH were all met. No constant or expectation was made wrong to force a failure.

## 4. Green runs (after the fix)

Same build command, rc 0. Filter
`StarboardRendererTest.*:StarboardRendererWrapperTest.*:StarboardRendererClientTest.*:PipelineImplTest.Seek*:PipelineImplTest.Underflow`,
3 runs:

| Run | Result | New tests |
|---|---|---|
| 1 | `[  PASSED  ] 66 tests.` | `[       OK ] ...SeekReportsOnlyHaveEnoughWhenPresenting (1 ms)`, `[       OK ] ...DeferredFlushDoesNotReportBufferingStateChange (1 ms)` |
| 2 | `[  PASSED  ] 66 tests.` | OK (5 ms), OK (1 ms) |
| 3 | `[  PASSED  ] 66 tests.` | OK (1 ms), OK (1 ms) |

66 = the 64 baseline tests plus the 2 new ones. Logs: `green-{1,2,3}.log` in the scratch folder.

## 5. nplb

The nplb binary does not contain the changed code: `ninja -t commands nplb` has 0 references to
`starboard_renderer.o`. So this is a sanity check of the build, not a test of the fix.

| Run | Filter | Result | Baseline (`wip-*-nplb-run1`) |
|---|---|---|---|
| Simulator | `SbUrlPlayer*:SbPlayerUrlTest*:SbPlayer*Seek*:SbPlayerGetMediaTimeTest*-*fairplay*` | 43 passed, including all 11 URL player tests (3 `SbPlayerUrlTest`, 8 `SbUrlPlayerPrepareTest`) | 11 of 11 (URL filter only) |
| Apple TV | `SbUrlPlayer*:SbPlayerUrlTest*` | 11 passed | 11 of 11 |

Note on the simulator run. The first run used the filter without `-*fairplay*`. It passed every
URL player test, then failed in
`SbPlayerGetMediaTimeTest.TimeAfterSeek/..._punch_out_key_system_com_youtube_fairplay`
("Failed to write all samples", `player_test_fixture.cc:334`). The fixture's teardown CHECK
(`player_test_fixture.cc:528`) then ended the process. This is a non-URL FairPlay variant of a
Starboard test, in a binary that does not link the changed file, so it cannot come from this
change. There is no earlier run of this filter to compare with, so whether it also fails at HEAD
is not shown by a run. Logs: `runs/impl-issue1-nplb-sim.log` (first run),
`runs/impl-issue1-nplb-sim-nofp.log`, `runs/impl-issue1-nplb-device.log`.

## 6. Page measurement (spec 7.2 and 7.3)

`impl/measure.sh issue1` (simulator) and `impl-device/measure_dev.sh issue1` (Apple TV): 3
launches each of `single`, `double` and `triple` with `runs=3`, plus the destroy and pauseplay
probes. Logs: `runs/impl-issue1-*.log` and `runs/device-issue1-*.log`. The counts come from
`metrics.py` (scratch folder), which gives exactly the spec's baseline numbers on the `wip-*` logs.

### Primary: page metrics

| Metric | Sim baseline (`wip-sim`) | Sim after | Device baseline (`wip-device`) | Device after |
|---|---|---|---|---|
| Page result | 27 of 27 PASS | 27 of 27 PASS | 24 PASS, 3 FAIL | 27 of 27 PASS |
| page `seeked` events | 36 | 27 (1 per run) | 29 | 27 (1 per run) |
| page `seeked` at readyState 2 | 14 | 0 | 4 | 0 |
| page `seeked` at readyState 3 | 22 | 27 | 25 | 27 |
| `seekMs` single (min / median / max) | 3 / 5 / 104 | 87 / 107 / 115 | 3 / 357 / 410 | 313 / 335 / 450 |
| `seekMs` double | 56 / 63 / 79 | 53 / 58 / 73 | 309 / 758 / 2546 | 274 / 375 / 447 |
| `seekMs` triple | 27 / 35 / 44 | 27 / 37 / 56 | 237 / 1531 / 6443 | 320 / 408 / 566 |
| `waiting` per seek (seeking to seeked) | 2 for every readyState-2 `seeked` | at most 1 | 2 for every readyState-2 `seeked` | at most 1 |

- On the simulator, the single-seek `seekMs` moved from 3-5 ms (early `seeked`) to 87-115 ms. That
  matches the AVPlayer seek latency in the spec (80-124 ms), as expected.
- The extra `seeked` events in the baselines (36 and 29 for 27 runs) are early `seeked` events of
  intermediate seeks in `double` and `triple`. The page's own `seekedEvents` field shows the same
  thing: it was 2 in 9 of the 27 `wip-sim` runs and in 1 of the passing `wip-device` runs. After the
  fix it is 1 in all 27 runs on both targets.
- The 3 device FAILs in the baseline were the start-lag kind (REBASE section 5). None happened in
  these 27 runs. The fix is not expected to change start lag, so treat that as run-to-run variation,
  not as an effect of the fix.
- The device `double` and `triple` medians are lower than the baseline's. The seek time on the
  device varies a lot between runs (up to 6.5 s in the baseline). With 9 runs per case, this is
  not evidence of a change.

### Supporting: tracing counts (local only)

| Grep | Sim baseline | Sim after | Device baseline | Device after |
|---|---|---|---|---|
| `FinishSeek -> queue seeked ready_state=2` | 21 of 63 | 0 of 54 | 9 of 56 | 0 of 54 |
| `WMPI::OnBufferingStateChange HANDLED state=0` | 21 | 0 | 9 | 0 |
| `WMPI::OnBufferingStateChange IGNORED (IsPendingSeek) state=0` | 33 | 0 | 44 | 0 |
| `StarboardRenderer::OnBufferingStateChange (posted task runs) state=0` | 54 | 0 | 53 | 0 |

### Probes

| Probe | Sim baseline | Sim after | Device baseline | Device after |
|---|---|---|---|---|
| destroy | seek to 500 `seeked` rs=3; destroy during seek to 100; done | same; 0 state=0 posts (baseline 2, both ignored) | `seeked` rs=3; done | same; 0 state=0 posts (baseline 2) |
| pauseplay | done, no seeks | done, unchanged | done | done, unchanged |

### Seek-to-end and seek-while-paused gates

- The seek test page (`Desktop/upstream-v1/test-pages/hls-urlplayer/hls-seek-ticket-test.html`)
  has only `single`, `double`, `double0` and `triple`, all seeking to fixed targets (100 to 400 s).
  It has no seek-to-end or paused-seek case. I did not edit it.
- **Seek while paused:** the existing probe page (`scratchpad/probe/probe.html`, served on 8090)
  already has `case=pausedseek`: pause, seek to 300, then seek to 100 while paused, then play.
  I ran it unchanged. Pass criterion (spec 7.2): the seek ends through Presenting, with readyState
  3 or more at `seeked`.

  | | `seeked` to 300 | `seeked` to 100 | flush HAVE_NOTHING | Result |
  |---|---|---|---|---|
  | Simulator | rs=3, 85 ms | rs=3, 40 ms | 0 | PASS |
  | Apple TV | rs=3, 802 ms | rs=3, 148 ms | 0 | PASS |

  Both `FinishSeek` lines are `ready_state=3`. There is no `wip-*` baseline for this probe.
  Logs: `runs/impl-issue1-pausedseek.log`, `runs/device-issue1-pausedseek.log`.
- **Seek to the end:** no case exists in either page, so it was not run here. A separate page was
  added later; see section 10.1.

## 7. Device

`xcrun devicectl list devices` showed `Abhijeet-TVOS` as `available (paired)`. Built
`ninja -C out/tvos-arm64-device_qa cobalt nplb media_unittests -j50` (rc 0). Ran device nplb,
`measure_dev.sh issue1` and the pausedseek probe, with
`python3 -m http.server` on `192.168.1.6:18080` (test pages) and `192.168.1.6:18090` (probe). I
stopped both servers afterwards. Results are in sections 5 and 6. The device `media_unittests`
was built but not run (not requested).

## 8. Deviations from the spec, with evidence

| Spec | Done | Why |
|---|---|---|
| Fix keeps the `if (buffering_state_ != BUFFERING_HAVE_NOTHING)` guard implicitly | Guard removed; plain assignment | Without the post, the guard only avoids assigning the same value (`starboard_renderer.cc` Flush at HEAD) |
| Test 1: `OnBufferingStateChange(BUFFERING_HAVE_ENOUGH, _)` and `.Times(1)`; `StartPlayback(player)` | `BUFFERING_CHANGE_REASON_UNKNOWN` instead of `_`; no `.Times(1)`; `ASSERT_NO_FATAL_FAILURE(StartPlayback(player))` | Matches the existing tests (`OnPlayerStatusCallbacksPresenting`, `StatisticsReportBytesDecodedAsDeltas`). An `EXPECT_CALL` with no `Times` expects exactly one call |
| Test 2: mechanism UNVERIFIED | Implemented with existing mocks (section 2) | `WriteAndDeallocateSample()` already holds a read in flight through `OnRead` |
| Red run filter `StarboardRendererTest.*` | The two new tests only | Task instruction |
| nplb filter `SbUrlPlayer*:SbPlayer*Seek*:SbPlayerGetMediaTimeTest.*` | `...:SbPlayerGetMediaTimeTest*-*fairplay*` | The tests are parameterized (`SbPlayerGetMediaTimeTests/SbPlayerGetMediaTimeTest.TimeAfterSeek/...`). The FairPlay variant aborts on the simulator (section 5) |
| Seek-while-paused cases to be added to the test page | Existing `pausedseek` case in the probe page used; no page edited | Task instruction not to edit the page |
| Build `cobalt nplb media_unittests` together | `media_unittests` first (red and green), then `cobalt nplb` | Test-first order |

## 9. Still unverified

- **DCHECK-on run** of `StarboardRendererTest.*` (spec 6 step 5). Both QA builds have
  `dcheck_always_on = false`. It needs a new build config, which needs the owner's permission. Pending.
- **The committed tree on its own.** The builds used the working tree, which also has the
  tracing. The only difference from the commit is `LOG` lines and a timing macro in the 10 traced
  files. I did not build the commit without the tracing, because that needs a stash, a checkout or a
  new out dir. CI on the PR would cover it.
- ~~Seek to the end~~: done, section 10.1. Not a risk on the URL player.
- ~~Non-URL YouTube on tvOS (SbPlayer path)~~: done, sections 10.2 to 10.5.
- An **Android TV** build, and `media_unittests` on Linux and Android CI. Required by spec 7.4
  before landing; not run.
- Whether `ended` going false after a seek to `duration` while ended and paused (simulator, MSE
  `end` case) predates the fix. On the Apple TV `endedseek` passes (section 10.3). Not run on the
  simulator.
- The loading icon seen in YouTube after seeks: no before-fix comparison on the device.
- Whether the nplb FairPlay `SbPlayerGetMediaTimeTest` abort on the simulator also happens at
  HEAD. Its binary does not contain the change, but no comparison run was done.
- Before sending: talk with the author of #6178 and #10105, and reopen or link b/492224356 (spec 6).
- Out of scope, unchanged: the null `player_bridge_` Flush hang, and the `Refs:` trailers on
  `b67c12d397842`, `706b91b7be800` and `d6c0ecd7cfd7a`.

## 10. Follow-up verification (2026-12-10 and 2026-12-11)

All of these runs used `b448c4ea45fe7` plus the uncommitted tracing. "Base" means the same tree
with the fix reverse-applied in the working tree and restored afterwards; the restore was checked
each time (`git diff HEAD --stat`: the same 10 files, 449 insertions, 1 deletion).

### 10.1 Seek to the end, URL player (`ISSUE-1-SEEKEND.md`)

- Page: `seek-end-test.html` (copy in `test-pages/`), 6 cases: seek to `duration` and to
  `duration - 0.2` while playing and while paused, a paused seek to the middle, and a seek to the end
  followed straight away by a seek to the middle.
- 54 runs: simulator fix 18/18, simulator base 18/18, Apple TV fix 18/18. Every `seeked` at
  readyState 3. No seek was still `seeking` at the 10 s timeout.
- The completion handler reports Presenting for its ticket unless a newer seek replaced it, and
  EndOfStream comes separately, so a seek to the end gets both. On the Apple TV, EndOfStream came
  before Presenting in 6 of 9 end runs and the seek still ended. The EOS risk of spec section 8 does
  not occur on the URL player.

### 10.2 MSE, non-URL path, simulator (`ISSUE-1-MSE.md`)

- Page: `mse-seek-test.html` (copy in `test-pages/`), fragmented MP4 (H.264 + AAC) remuxed from the
  x36xhzz stream with `mse/make_media.py`. Every log has `SbPlayerCreate` and no URL player.
- Base: 11 early `seeked` (readyState 2, 2 to 7 ms after the seek, Presenting 200 ms to 1.5 s
  later), each paired with a handled flush HAVE_NOTHING. **This reproduces issue 1 on the non-URL
  path**, which was only predicted from the code before. The rate is lower than on the URL player
  (11 of 105 posts handled, against 21 of 54), because the pipeline seek ends 1 to 2 ms after
  `WMPI::Seek` and the HAVE_NOTHING usually arrives first and is dropped.
- Fix: 0 early `seeked` in 120 seeks, all at readyState 4, 0.2 to 8.4 ms after Presenting.

### 10.3 MSE media problem and `endedseek`

- In the source stream, segment 10 (`url_856/...ts`, 100 to 110 s) is truncated at 98 KB (others
  0.7 to 1.2 MB), so `mse/media/` has 34 of about 600 frames there. A manual seek to 104.6 s on the
  Apple TV gave `AVSBDL decode failed ... -12909` (bad data), `OnPlayerError`, a media element
  error and a black screen. This is a test-media problem, not the fix: no early `seeked` in the 47
  seeks before it. Segments 39, 42 and 58 are empty and 61 is short.
- `mse/media-b/` was built from the intact source segments 11 to 34:
  `python3 -I mse/make_media.py <playlist of segments 11-34> <test root>/mse/media-b 24`
  (24 segments, 240 s, every segment about 600 video and 431 audio frames). Launch the page with
  `&media=mse/media-b/`. Manifest copy: `test-pages/mse-media-b-manifest.json`.
- New page case `endedseek`: play to `ended`, seek to `duration` while ended and paused, then
  seek to `duration - 0.2` and play. Apple TV, fix, 2 runs: PASS. `video.ended` stays true at
  240.0 s after the seek to `duration` (no new `ended` event), and `ended` fires again after
  step B.

### 10.4 YouTube on the Apple TV (`runs/youtube-device-203259.log`)

| Path | Seeks | Flush HAVE_NOTHING delivered | Early `seeked` | `seeked` after Presenting | Latency to `seeked` |
|---|---|---|---|---|---|
| URL player (AVPlayer) | 6 | 0 | 0 | 6 of 6, readyState 3 | 337 to 955 ms |
| Non-URL (SbPlayer, Opus + MP4) | 9 | 0 | 0 | 9 of 9, readyState 4 | 522 to 1227 ms |

- All URL completions were `finished=1` for the current ticket; no superseded or dropped seeks; 0
  slow `SbPlayerGetInfo`.
- The non-URL seeks were long jumps into unbuffered data, and none overlapped.
- The user saw a short loading icon after seeks. `seeked` now comes when the player has really
  presented (0.3 to 1.2 s here). Whether the icon is new or longer than before was not compared.

### 10.5 Manual MSE testing on the Apple TV (`mse/DEBUG.md`)

| Log | Seeks | Ended by `seeked` | Early `seeked` | Errors |
|---|---|---|---|---|
| `mse-device-manual-231618.log` (`mse/media/`) | 77 | n/a | 0 before the decode error | decode error at 104.6 s (10.3) |
| `mse-device-manual-b-231955.log` (`media-b`) | 35 | 28 (7 superseded) | 0 | 0 |
| `mse-device-manual-b-111413.log` (`media-b`) | 16, all in the buffer | 12 (4 superseded) | 0 | 0 |

- In the last session the pipeline seek ended 3 to 23 ms after `WMPI::Seek`, which is the window
  in which the base build could end a seek early. With the fix, every `seeked` came 1 to 4 ms after
  Presenting, at readyState 4. Latency 151 to 1510 ms, median 399 ms.
- The remote key codes from the code are right on hardware: Left 37, Up 38, Right 39, Down 40,
  Select 13.
- A long session ends when the devicectl console link drops ("The connection was invalidated"),
  for example when the TV goes idle. The Mac's IP can also change; `tools/scratchpad/mse/manual_b.sh`
  now reads it from `en0`.

### 10.6 Summary

Issue 1 is fixed on both paths on the device. Across the live device testing with the fix (YouTube
URL 6, YouTube non-URL 9, MSE 51 completed or superseded seeks), there were 0 early `seeked`, 0 stuck
seeks and 0 flush HAVE_NOTHING delivered. The only errors came from the broken test segment.

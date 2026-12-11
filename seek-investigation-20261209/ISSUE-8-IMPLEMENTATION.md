# Issue 8: StarboardRenderer::Flush drops flush_cb without a player bridge

- Date: 2026-12-11. Branch `wip/issue-8-starboard-renderer-flush-without-bridge`, from
  `main_dec_9` (`ae64fb7e1b852`).
- Fix commit: `4bc9aa2a009ba` "media: Run flush_cb in StarboardRenderer::Flush without a player
  bridge".
- Line numbers are for `media/starboard/starboard_renderer.cc` on `main_dec_9` unless stated
  otherwise.
- Issue numbers refer to `REPORT.md` on `wip/issue-1-starboard-renderer-flush-no-have-nothing`
  (row 8: "`Flush` returns without running `flush_cb` when `player_bridge_` is null").

## 1. Analysis

`Flush()` (`:420-453`) returned at `:425-427` when `player_bridge_` was null, without running
`flush_cb`. `Renderer::Flush()` (`media/base/renderer.h`) requires the callback to run; the
pipeline seek waits for it in a `SerialRunner` (`media/base/pipeline_impl.cc:421-433`).

### When is `player_bridge_` null?

| Path | Where | `state_` | `init_cb` |
|---|---|---|---|
| Before `Initialize()` | constructor | `STATE_UNINITIALIZED` | not given yet |
| Concealed at `Initialize()` | `:279-284` | `STATE_ERROR` | run with `PIPELINE_ERROR_ABORT` |
| No audio or video stream | `:300-307` | stays `STATE_UNINITIALIZED` | run with `DEMUXER_ERROR_NO_SUPPORTED_STREAMS` |
| Waiting for CDM | `:326-335` | `STATE_INIT_PENDING_CDM` | pending |
| Waiting for Android overlay | `:341-355`, `:398-409` | `STATE_INITIALIZING` | pending |
| Waiting for SbWindow handle | `:357-361`, `:411-415`; URL player `:286-292` | `STATE_INITIALIZING` | pending, until `OnSbWindowHandleReady` (`:650-659`) |
| Overlay factory missing / overlay failed (Android) | `:751-758`, `:1467-1475` | `STATE_ERROR` | run with `DECODER_ERROR_NOT_SUPPORTED` |
| Concealed or error before creation | `CreatePlayerBridge` `:810-817` | `STATE_ERROR` | run with `PIPELINE_ERROR_ABORT` |
| SbPlayer creation failed | `CreatePlayerBridge` `:908-922` (reset at `:910`) | `STATE_ERROR` | run with `DECODER_ERROR_NOT_SUPPORTED` |
| Re-creation guard | `CreatePlayerBridge` `:859` | `STATE_INITIALIZING` | pending; bridge is created right after (`:867`/`:884`) |
| Destructor | `:235` | any | not relevant, object is going away |

Paths that do NOT null the bridge: `OnPlayerError` (`:1322-1333`, sets `STATE_ERROR` only),
`OnConcealFallbackSuspend` (`:1434-1443`, calls `player_bridge_->Suspend()` and keeps the
bridge), `FlushAndSuspendActiveRenderers` (`:1382-1426`, does not call `Flush()`).

So, outside the destructor, `player_bridge_` is null exactly when initialization has not
succeeded yet or has failed. After `CreatePlayerBridge()` succeeds, nothing resets it.

### Can a caller reach `Flush()` in those states?

- `PipelineImpl::RendererWrapper::Seek` (`media/base/pipeline_impl.cc:397-406`) only flushes in
  `kPlaying`. `kPlaying` is set in `CompleteSeek` (`:1084`), which runs only after renderer
  initialization reported `PIPELINE_OK` (an error goes to `OnPipelineError`, `:1070-1073`).
- `MojoRenderer::Flush` (`media/mojo/clients/mojo_renderer.cc:133-153`) answers locally when
  `encountered_error_` is set. `StarboardRendererClient` forwards through
  `MojoRendererWrapper::Flush` (`media/mojo/clients/mojo_renderer_wrapper.cc:23-24`).
- `MojoRendererService::Flush` (`media/mojo/services/mojo_renderer_service.cc:89-102`) DCHECKs
  `STATE_PLAYING || STATE_ERROR` and runs the callback itself in `STATE_ERROR`. It reaches
  `STATE_PLAYING` only on a successful init (`:245-253`); a failed init sets `STATE_ERROR`
  (`:247-250`). `StarboardRendererWrapper::Flush`
  (`media/mojo/services/starboard/starboard_renderer_wrapper.cc:308-312`) forwards as is.

Verdict: not reachable through the pipeline today, which matches REPORT row 8 (0 of 19 runs).
The only theoretical way in is a misbehaving or compromised renderer process sending `Flush`
over Mojo before init completes: `MojoRendererService` only DCHECKs the state, so in a release
build it would forward to `StarboardRenderer::Flush` in `STATE_INITIALIZING` or
`STATE_INIT_PENDING_CDM`. The fix is a correctness fix for the renderer on its own terms.

### How other code handles a Flush with nothing to flush

- `RendererImpl::Flush` (`media/renderers/renderer_impl.cc:225-250`): in `STATE_FLUSHED` it
  completes the flush; in any other non-playing state it DCHECKs `STATE_ERROR` and also drops
  the callback. Upstream relies on the same "callers never flush after an error" guarantee.
- `MojoRendererService` and `MojoRenderer` run the callback themselves after an error (above).
- `StarboardRenderer` itself, after a runtime `OnPlayerError`, still has a bridge, so `Flush()`
  runs `flush_cb` and even sets `STATE_FLUSHED` (`:450`). Dropping the callback only in the
  no-bridge case was inconsistent with that.

### Chosen behavior

Run `flush_cb` and log a warning. Do not touch `state_`:
- `StartPlayingFrom()` (`:455-492`) uses `player_bridge_->Seek()` once `state_ ==
  STATE_FLUSHED`. Setting `STATE_FLUSHED` without a bridge would turn a hang into a null
  dereference.
- Leaving `state_` as is keeps the `STATE_ERROR` early return at `:486-489`. In the
  pre-init states (`UNINITIALIZED`, `INIT_PENDING_CDM`, `INITIALIZING`) a following
  `StartPlayingFrom()` would still hit `DCHECK_EQ(state_, STATE_ERROR)`; that is a contract
  violation by the caller (start before init) and is left to the DCHECK.
- `buffering_state_` is `BUFFERING_HAVE_NOTHING` from construction (`:196`). It is only written
  in `Flush()` past the null check (`:438`) and in `OnPlayerStatus` (`:1302`), which returns early
  without a bridge (`:1283`). So no buffering update is needed and the `StartPlayingFrom()` DCHECK
  on it (`:457`) holds.
- `playback_rate_` is not reset. The normal path resets it right after `PrepareForSeek()`, as part
  of stopping a player; with no player there is nothing to stop.

## 2. Test (red first)

`StarboardRendererTest.FlushWithoutPlayerBridgeRunsFlushCallback` in
`media/starboard/starboard_renderer_unittest.cc`. It uses a real path with no production hook:
the mock `SbPlayerInterface::Create` returns `kSbPlayerInvalid`, so `CreatePlayerBridge()`
resets the bridge and reports `DECODER_ERROR_NOT_SUPPORTED` (same setup as
`InitializeWithInvalidSbPlayer`). Then:

1. `Flush(flush_future.GetCallback())` with a `base::test::TestFuture<void>`, and
   `EXPECT_TRUE(flush_future.Wait())`. `Wait()` runs a RunLoop until the callback arrives or the
   TaskEnvironment run timeout (10 s) expires; `TestSuite` makes the timeout a gtest failure
   rather than a crash.
2. `StartPlayingFrom(0)`. The SbPlayer interface mock is a `StrictMock`, so any `Seek` call on a
   player would fail the test; none is expected because `state_` is `STATE_ERROR`.

Red run, before the fix (simulator, `media_unittests-red.log`), verbatim excerpt:

```
[ RUN      ] StarboardRendererTest.FlushWithoutPlayerBridgeRunsFlushCallback
...
[INFO:media/starboard/starboard_renderer.cc:912] StarboardRenderer::CreatePlayerBridge() failed to create a valid SbPlayerBridge - ""
base/test/test_future.h:209: Failure
Failed
RunLoop::Run() timed out. Timeout set at TaskEnvironment@base/test/task_environment.cc:458.
...
../../media/starboard/starboard_renderer_unittest.cc:426: Failure
Value of: flush_future.Wait()
  Actual: false
Expected: true
Flush() did not run flush_cb without an SbPlayerBridge
[  FAILED  ] StarboardRendererTest.FlushWithoutPlayerBridgeRunsFlushCallback (10014 ms)
```

This is the logical failure: init failed as intended (`CreatePlayerBridge() failed`), then
`flush_cb` never ran and the wait timed out. No other expectation failed.

## 3. Fix

In `Flush()`, the `!player_bridge_` branch now logs
`StarboardRenderer::Flush() called without an SbPlayerBridge, state=<state_>` at WARNING and
runs `flush_cb` synchronously (the same way the normal path runs it when no read is in flight),
with a comment explaining why `state_` is not changed. 9 lines added, nothing else changed.

## 4. Green runs

Build: `ninja -C out/tvos-arm64-simulator_qa media_unittests -j50`, exit 0. Run on the tvOS
simulator (Apple TV 4K 3rd gen, tvOS 18.5) with `xcrun simctl launch --console-pty`.

- New test alone (`media_unittests-green.log`):
  `[       OK ] StarboardRendererTest.FlushWithoutPlayerBridgeRunsFlushCallback (5 ms)`,
  `[  PASSED  ] 1 test.` The log shows
  `WARNING:media/starboard/starboard_renderer.cc:431] StarboardRenderer::Flush() called without
  an SbPlayerBridge, state=5` (5 = `STATE_ERROR`).
- Suite, filter `StarboardRendererTest.*:StarboardRendererWrapperTest.*:StarboardRendererClientTest.*`
  (`media_unittests-suite.log`): `[  PASSED  ] 62 tests.` (31 `StarboardRendererTest`, including
  the new one; 16 `StarboardRendererWrapperTest`; 15 `StarboardRendererClientTest`). No failures.

clang-format on both changed files produces no diff.

## 5. Clean apply onto the issue 1 fix

`b448c4ea45fe7` ("media: Do not report BUFFERING_HAVE_NOTHING from StarboardRenderer::Flush()")
edits the same function. Checked in a temporary detached worktree at `b448c4ea45fe7`, removed
afterwards:
- `git apply --check` of `git format-patch -1 4bc9aa2a009ba`: applies cleanly to both files.
- `git cherry-pick --no-commit 4bc9aa2a009ba`: auto-merged both files with no conflict; the
  resulting hunk in `Flush()` is identical. The issue 1 change is below the null check, so the
  two do not overlap.

## 6. Not verified, or left out on purpose

- The new test covers the creation-failure path only. The pre-init paths (waiting for CDM,
  SbWindow, overlay) take the same branch, but flushing there is a caller contract violation,
  so no test was added for them.
- A `StartPlayingFrom()` after such a pre-init flush still hits its DCHECK; not changed.
- No page or device run: the path is not reachable from the pipeline (section 1).
- `RendererImpl` upstream drops the callback in `STATE_ERROR` too; not changed.

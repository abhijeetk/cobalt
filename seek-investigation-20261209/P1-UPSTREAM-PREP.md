# P1: preparing the done fixes for upstream review

- Date: 2026-12-11.
- Scope: local preparation only. Nothing was pushed, posted, commented or uploaded. The owner decides
  when and where each change goes.
- Branch: `wip/p1-upstream-ready`, from `main_dec_9` = `ae64fb7e1b852`. It holds only the fix
  commits: no notes, no tracing.
- Tip: `4afcc6d57b0ba`.

## 1. Commits

Cherry-picked in this order, then reworded with a non-interactive `git rebase --exec` (message only,
`git commit --amend --no-verify -F`). Author and author date are unchanged.

| # | Old | New | Subject |
|---|---|---|---|
| 1 | `7d6796801b4fa` | `d5e6df3104dbf` | tvos: Drop completions of superseded URL seeks (PR 14549 copy) |
| 2 | `b67c12d397842` | `a001128d87ef3` | tvos: Report URL player media time without blocking |
| 3 | `706b91b7be800` | `d80d565130edb` | tvos: Do not report a dropped URL player seek as the media time |
| 4 | `d6c0ecd7cfd7a` | `d443ee5bbbbcb` | tvos: Do not read the URL player date in SbPlayerGetInfo() |
| 5 | `b448c4ea45fe7` | `e62d9227dfd68` | media: Do not report BUFFERING_HAVE_NOTHING from StarboardRenderer::Flush() |
| 6 | `f240ea31ad6fa` (= `0e1315173dc1f`) | `d96139e1989b8` | tvos: Run AVPlayerItem notification handlers on the main queue |
| 7 | `e2ca44ad3e808` (= `4bc9aa2a009ba`) | `4afcc6d57b0ba` | media: Run flush_cb in StarboardRenderer::Flush without a player bridge |

## 2. Message changes

### 2.1 Is a Bug line required?

- Commit messages on `main_dec_9` end with a bug ID: of the last 50, 42 have `Bug: <number>`, 7
  have `Issue:` or `Fixed:` with a number, and 1 (a revert) has none.
- `.github/workflows/lint.yaml`, job "Bug ID Check": on pull requests,
  `gsactions/commit-message-checker` requires the pattern `^(Bug|Fix|Fixed|Fixes|Issue): \d+$` in
  the PR title or description. So every PR needs a numeric bug ID. The commit message itself is
  not checked by CI, but PRs are squashed, so the PR description becomes the commit message.
- `PRESUBMIT.py` and `.pre-commit-config.yaml` do not check for a bug line.
- No bug number is known for issues 4, 8 and 10. Those five commits now end with `Bug: TBD`. `TBD`
  does not match `\d+`, so the Bug ID Check would fail until a real number replaces it. That is
  on purpose: it cannot slip through.

### 2.2 Changes, before and after

Commits 2, 3 and 4 (issue 4): the `Refs:` trailer pointed to local investigation files. It is
replaced by `Bug: TBD`. The rest of each body already stands on its own (no local file, no
investigation issue number, no `[ABHIJEET]`).

- `a001128d87ef3`
  - Before: `Refs: seek-investigation-20261209/REPORT.md issue 4, seek-investigation-20261209/GETINFO-FIX-ARCHITECTURE.md`
  - After: `Bug: TBD`
- `d80d565130edb`
  - Before: `Refs: seek-investigation-20261209/REPORT.md issue 4, seek-investigation-20261209/GETINFO-FIX-ARCHITECTURE.md, seek-investigation-20261209/GETINFO-FIX-IMPLEMENTATION.md`
  - After: `Bug: TBD`
- `d443ee5bbbbcb`
  - Before: `Refs: seek-investigation-20261209/REPORT.md issue 4, seek-investigation-20261209/GETINFO-FIX-ARCHITECTURE.md, seek-investigation-20261209/GETINFO-FIX-DEVICE.md`
  - After: `Bug: TBD`

Commits 6 and 7 (issues 10 and 8): no bug line before. Added a blank line and `Bug: TBD` at the
end. No other change.

Commits 1 and 5: unchanged (`Bug: 595132353` and `Bug: 492224356`).

### 2.3 Wording check of every message

Checked all seven messages for local file names, `seek-investigation`, `REPORT.md`, investigation
issue numbers, `[ABHIJEET]`, `.md` and em or en dashes. Only the three `Refs:` trailers matched.
The `#6178` and `#10105` in the issue 1 message are upstream PR numbers, and `b/307362589` is a
bug ID, so they stay. No wording change was needed in issues 1, 8 and 10 beyond the bug line.

## 3. Checks

### 3.1 Patch IDs

`git show <commit> | git patch-id --stable`, old against new:

| Old | New | patch-id | Result |
|---|---|---|---|
| `7d6796801b4fa` | `d5e6df3104dbf` | `3ec4a40f4adc8` | same |
| `b67c12d397842` | `a001128d87ef3` | `e763e4a16d835` | same |
| `706b91b7be800` | `d80d565130edb` | `9279dc87c13ca` | same |
| `d6c0ecd7cfd7a` | `d443ee5bbbbcb` | `c0f94a36783bf` | same |
| `b448c4ea45fe7` | `e62d9227dfd68` | `7a79d460cc46f` | same |
| `f240ea31ad6fa`, `0e1315173dc1f` | `d96139e1989b8` | `9ed923f85841c` | same |
| `e2ca44ad3e808`, `4bc9aa2a009ba` | `4afcc6d57b0ba` | `2bad80958969b` | same |

The code of every commit is byte-identical to the original.

### 3.2 Tree

`git diff wip/p1-upstream-ready 538fe3d0b3dd3^ -- . ':!seek-investigation-20261209'` is empty.
`538fe3d0b3dd3^` is the combined branch with all fixes and notes and without the tracing. So the
new branch has exactly the fix code of `wip/issue-1-8-10-combined`.

### 3.3 Does each fix apply on `main_dec_9` alone?

Checked with `git apply --cached --check` on a scratch index holding `main_dec_9`:

| Fix | Applies on `main_dec_9` alone |
|---|---|
| PR 14549 (`d5e6df3104dbf`) | yes |
| Issue 4, first commit (`a001128d87ef3`) | no: conflicts in `application_player.mm` and `url_player_create_test.cc`, it is written on top of PR 14549 |
| Issue 1 (`e62d9227dfd68`) | yes |
| Issue 10 (`d96139e1989b8`) | yes |
| Issue 8 (`4afcc6d57b0ba`) | yes; also on top of issue 1 alone, and issue 1 on top of issue 8 alone |

### 3.4 clang-format

`third_party/clang-format/script/git-clang-format --diff main_dec_9` on the changed lines of
`.cc`, `.h` and `.mm` files, with two binaries:

- `buildtools/mac_arm64-format/clang-format` (21.0.0git): "clang-format did not modify any files".
- `clang-format` 21.1.0 from the pre-commit cache (the version `.pre-commit-config.yaml` pins):
  same result.

### 3.5 Build

`ninja -C out/tvos-arm64-simulator_qa cobalt nplb media_unittests -j50` at the tip
`4afcc6d57b0ba`: rc 0. `args.gn` not touched, `out/tvos-arm64-device_qa` not touched. Only the tip
was built. The commits below it were not built one by one (see section 5).

Note: `out/tvos-arm64-simulator_qa` now holds the build of `wip/p1-upstream-ready`, not of the
combined branch (no tracing). Rebuild before any traced simulator run.

## 4. Tests on the tvOS simulator

Simulator `011B3A91-D628-43E8-969E-671832900A4B`, `--console-pty`. Logs and scripts in the session
scratchpad `/private/tmp/claude-501/s/861199886679/scratchpad/p1/` (temporary).

### 4.1 Targeted suites (sanity check)

- `media_unittests`
  `StarboardRendererTest.*:StarboardRendererWrapperTest.*:StarboardRendererClientTest.*`:
  64 of 64 passed.
- nplb `SbUrlPlayer*:SbPlayerUrlTest*`: 13 of 13 passed.

### 4.2 Full `media_unittests`

The iOS test launcher runs tests in batches inside one app process. A crash ends its batch, and
the rest of that batch is reported as "not run". Those were run again on their own, and the
crashing tests one at a time, on both builds.

| | `wip/p1-upstream-ready` | `main_dec_9` |
|---|---|---|
| Tests | 6,799 | 6,796 |
| Passed | 6,787 | 6,784 |
| Failed | 9 | 9 |
| Crashed | 3 | 3 |

The 3 extra tests on the branch are the new `StarboardRendererTest` cases (2 from issue 1, 1 from
issue 8). They pass.

Failures, the same 9 on both builds, so pre-existing:

- `MimeUtilTest.CommonMediaMimeType`
- `MojoDecoderBufferConverterTest.WriterSidePipeError` (10 s timeout)
- `PaintCanvasVideoRendererWithGLTest.CopyVideoFrameTexturesToGLTextureI420`,
  `CopyVideoFrameTexturesToGLTextureNV12`, `PaintI420`, `PaintI420NotSubset`, `PaintNV12`
- `SupportedTypesTest.IsDecoderSupportedVideoTypeBasics`,
  `SupportedTypesTest.IsDecoderSupportedVideoTypeWithHdrMetadataBasics`

Crashes, the same 3 on both builds, so pre-existing: `MediaServiceTest.InitializeRenderer`,
`MediaServiceTest.Idling`, `MediaServiceTest.MoreIdling`. Each crashes on its own too, with
`SEGV_ACCERR 4d55545a4d55545a` on both builds. `InitializeRenderer` creates a StarboardRenderer
through `CreateStarboardRenderer()`, so it was compared with care: it crashes the same way on
`main_dec_9`, so the fixes do not cause it. `MediaServiceTest.InterfaceFactoryPreventsIdling`
passes on both.

### 4.3 Full nplb

nplb has no launcher on iOS: a crash ends the whole run. A small runner restarts nplb after each
crash with the tests not yet run (whole suites as `Suite.*`, partial suites by name), and records
the crashing test. Both builds needed 43 runs.

| | `wip/p1-upstream-ready` | `main_dec_9` |
|---|---|---|
| Enabled tests | 4,300 | 4,294 |
| Passed | 250 | 244 |
| Skipped | 4,006 | 4,006 |
| Failed | 2 | 2 |
| Crashed | 42 | 42 |

The set of tests that did not pass is identical on both builds (4,050 names, compared with
`diff`). The 6 extra tests on the branch all pass:
`SbUrlPlayerPrepareTest.BackToBackSeeksReportPresentingOnce` (PR 14549),
`GetInfoReportsSeekTargetOnceSeekIsIssued`, `GetInfoIgnoresSeekBeforeInitialized`,
`GetInfoDoesNotBlockOnRateChangeOrSeek` (issue 4),
`SbUrlPlayerItemNotificationTest.DidPlayToEndFromBackgroundIsReportedOnMainThread` and
`PlaybackStalledFromBackgroundIsReportedOnMainThread` (issue 10).

Pre-existing on both builds:

- Skipped (4,006): SbPlayer tests that skip themselves on the simulator, mostly "Unsupported audio
  config." (3,090 lines in the `main_dec_9` logs), "Unsupported video config." (630) and
  "Unsupported output mode." (240).
- Failed (2):
  - `SbMediaCanPlayMimeAndKeySystem.MinimumSupport`: VP9 (`video/webm; codecs="vp09.00.41.08"`)
    is reported as not supported on the simulator.
  - `SbPlayerWriteSampleTests/SbPlayerWriteSampleTest.DiscardAllAudio/audio_beneath_the_canopy_aac_mono_dmp_video_null_output_punch_out_key_system_null`:
    already listed in `cobalt/testing/filters/tvos-arm64-simulator/nplb_filter.json`, which CI
    excludes.
- Crashed (42):
  - `SbDrmGetMetricsTest.SunnyDay` and `MultiplePlayerTest.SunnyDay`;
  - 40 SbPlayer tests with `key_system_com_youtube_fairplay`: 4 audio configurations each of
    `SbPlayerGetAudioConfigurationTest.{SunnyDay,MultipleSeeks}`,
    `SbPlayerGetMediaTimeTest.{SunnyDay,TimeAfterSeek}` and
    `SbPlayerWriteSampleTest.{WriteSingleBatch,WriteMultipleBatches,LimitedAudioInput,PartialAudio,DiscardAllAudio,SecondaryPlayerTest}`.
    The first crash report (`nplb-2026-12-11-181751.ips`) is `EXC_BAD_ACCESS` in DRM code. FairPlay
    is not expected to work on the simulator. This build is `qa`, while CI builds `devel` and runs
    on "Apple TV 4K (3rd generation)", so CI may behave differently.

One note on the branch run: the runner first missed `FAILED` lines of parameterized tests (they end
with `, where GetParam() = ...`), so the `DiscardAllAudio` test was run 5 times and listed as "not
run". It failed every time. The runner was fixed before the `main_dec_9` run, and the branch
result above counts it as failed.

## 5. Proposal for what remains (for the owner)

### 5.1 Bug numbers

- Issue 4 (3 commits), issue 10 and issue 8 need a bug ID: replace `Bug: TBD`. The Bug ID Check in
  `lint.yaml` needs a number in the PR description.
- Issue 1 has `Bug: 492224356`. P1 also lists "reopen or link b/492224356": its state could be
  checked before the PR goes up.
- PR 14549 has `Bug: 595132353`.

### 5.2 Order and PR split

PRs are squashed when they merge, so one PR per commit keeps each change reviewable and
revertable on its own. A possible order:

1. PR 14549 (already open; `d5e6df3104dbf` is only a local copy and is not sent again). It needs
   to land before issue 4.
2. Issue 4, after PR 14549 has landed: `a001128d87ef3`, then `d80d565130edb`, then
   `d443ee5bbbbcb`. These are stacked: each depends on the one before. They could go as three
   PRs in that order, or as one PR if the reviewer prefers (it would then squash into one
   commit, and the three messages would need merging into one).
3. Issue 1 (`e62d9227dfd68`): the code applies on `main_dec_9` alone and touches only
   `media/starboard/`. Its URL player results were measured with PR 14549 and issue 4 underneath
   (`ISSUE-1-FLUSH-PLAN.md`, header). It could go up in parallel, but landing it after PR 14549
   keeps the URL player behaviour the same as what was measured.
4. Issue 10 (`d96139e1989b8`) and issue 8 (`4afcc6d57b0ba`): independent, any time. Issue 10
   touches `application_player.mm`, like PR 14549 and issue 4, but in other places: it applies
   cleanly both on `main_dec_9` and on top of them. Issue 8 touches the same two files as issue 1
   and applies before or after it.

For a separate PR, cherry-pick the commit onto the current `main`, as `main_dec_9` is two days
old. Each PR then needs its own build and CI run.

### 5.3 Other items

- Talk with the author of #6178 and #10105 before the issue 1 PR: it reverts the effect of
  #10105 (the flush HAVE_NOTHING report) and keeps the underflow goal of #6178.
- Android TV seek smoke test for issue 1: `StarboardRenderer::Flush()` is shared code, and the
  change was only run on tvOS (simulator and Apple TV).
- The commits below the tip were not built one by one. The patches are unchanged from the
  originals, and CI builds each PR.
- No device run was done for this branch: the patches are the same as on
  `wip/issue-1-8-10-combined`, but issue 10 and issue 8 were never run on the Apple TV.

# Review: GETINFO-FIX-ARCHITECTURE.md

- Date: 2026-12-10
- Reviewed: `GETINFO-FIX-ARCHITECTURE.md` (draft) and the sketch diffs in `getinfo-fix/`.
- Base: `main_dec_9`, HEAD `ae64fb7e1b852`. Code was read at HEAD (`git show HEAD:<path>`).
- Method: an independent reviewer (no prior conclusions given) read the document, the logs
  it cites in `runs/`, the code at HEAD and the appletvos SDK headers. Read-only; nothing was
  built or run. Its key claims were then rechecked by hand.
- Labels: **VERIFIED** (rechecked in code, header or log), **REVIEWER** (reviewer's evidence,
  not rechecked), **UNVERIFIED** (not established), **WRONG** (refuted).

## Verdict

The problem is real and the design is sound. Go ahead, but fix the document first:

- The blocks are attributed to seeks. They line up with AVPlayer rate changes around seeks
  and at startup. The logs cannot separate "rate change" from "seek" as the cause.
- The visible benefit is mostly at startup (`playing` delayed 15-601 ms) and for tasks queued
  behind a block (teardown about 58 ms). The freeze after a seek is dominated by AVPlayer's own
  seek time, so the fix will not shorten it much (REVIEWER).
- After the fix, other AVFoundation getters become the first read in GetInfo. Nobody has
  measured whether they then block.

## Rechecked claims

| # | Claim | Status | Evidence |
|---|---|---|---|
| 1 | Starboard contract: GetInfo is "expected to be inexpensive and thread safe" | VERIFIED | `starboard/player.h:595-597` |
| 2 | Call path from the Mojo time poll to `AVPlayer.currentTime` (doc section 2) | REVIEWER (VERIFIED hop by hop) | `mojo_renderer_service.cc:271,291-299`; `starboard_renderer.cc:548`; `sbplayer_bridge.cc:626`; `player_get_info.mm:51-52,71` |
| 3 | The 599 ms example shows a slow AVPlayer seek | **WRONG** | `runs/sim-single.log`: startup seek to 0 completes (`since_issue_us=199`), then `setPlaybackRate 1 avplayer_rate=0`, then `SLOW total_us=599628 currentTime_us=599610`. It is a startup block |
| 4 | Short blocks follow every seek | Timing VERIFIED, cause UNVERIFIED | `runs/getinfo-tb-single.log`: blocks of 31, 59 and 38 ms (`ct_us=31030`, `58927`, `38089`) come 32, 60 and 39 ms after `setPlaybackRate 0`. `PrepareForSeek` sets rate 0 milliseconds before each seek, so the two cannot be told apart from these logs |
| 5 | Blocks are not caused by the tracing logs | VERIFIED (the doc does not show it) | `runs/sim-{single,double}-nomainct.log` (no `currentTime` read on main): `SLOW total_us` 40589 to 597370 |
| 6 | Platform precedent for the design | VERIFIED (missing from the doc) | `starboard/tvos/shared/media/av_sample_buffer_synchronizer.mm:118-135`: seek target while `seeking_`, else `CMTimeConvertScale(synchronizer_.currentTime, 1000000, kCMTimeRoundingMethod_QuickTime)` clamped with `std::max(..., 0ll)` |
| 7 | After step 1+2, `-duration` is the first AVFoundation read in GetInfo | VERIFIED code; blocking UNVERIFIED | `application_player.mm` `-duration` reads `_player.status`, `currentItem.status`, `currentItem.duration`. Never measured as the first read |
| 8 | `start_date` has no reader in the whole tree | **WRONG** for the whole tree; right for tvOS | `chromecast/starboard/media/media/starboard_api_wrapper_14.cc:53`, `_15.cc:114` (not a tvOS build) |

## Reviewer findings not rechecked (REVIEWER)

| # | Finding | Evidence given | Sev |
|---|---|---|---|
| 9 | After seeks, posted HAVE_ENOUGH runs within 10 ms. At startup the delay is 15-60 ms, and 404 / 512 / 601 ms in the slow runs | `sim-double-nomainct`, `sim-triple`, `sim-single` | high |
| 10 | In the slow regime the block ends at the seek completion | `SLOW ... mono_us=537515997865` vs `completion ... mono_us=537515997853` | med |
| 11 | Teardown waited about 58 ms behind a 60 ms GetInfo | `sim-probe-destroy.log` | low |
| 12 | `currentItem` and `timebase` are marked `NS_SWIFT_NONISOLATED`. That marks thread safety, not "never blocks": `currentTime` has the same marker and blocks | `AVPlayer.h:255,291`; `AVPlayerItem.h:396`; `CMSync.h:61` | med |
| 13 | `CMTimebaseGetTime` not blocking is measured only (max 184 µs in total), never during a 400-600 ms block | 7 `getinfo-tb-*` logs, 3,030 samples | med |
| 14 | Post-seek dip: the timebase reads 6-22.6 ms below the target right after a seek (e.g. `tb_t=499.992 tb_rate=1 ct=500`). The sketch exposes it; `PipelineImpl` clamps it | `getinfo-tb-single.log`; `pipeline_impl.cc:1552-1556` | low |
| 15 | The timebase lags rate changes: `tb_rate=1` 31-72 ms after rate 0. A pause without a seek over-reports by tens of ms | `getinfo-tb-*` | low |
| 16 | At playback start the timebase can read about -21 ms | `getinfo-tb-*` | low |
| 17 | The latest seek finishing with `finished=NO` and no newer seek would clear the pending flag and expose the old position | `AVPlayer.h:351-353` | low |
| 18 | No lock cycles in the proposed `@synchronized` use | `application_player.mm:679,714,735,760`; `player_manager.mm:82-88` | - |
| 19 | Minor number errors: frames+date max is 30.9 ms, not "no sample above 30 ms"; 3 of the 19 startup seeks took 33-39 ms, not microseconds | logs | low |

## Sketch diffs (REVIEWER)

`step1-media-time.diff`:
- The dropped-seek clears from doc section 6.2 are missing; a dropped seek leaves the flag set
  forever.
- The clamp at 0 is missing.
- There is no hold-until-caught-up, so the post-seek dip (row 14) remains.
- It uses `kCMTimeRoundingMethod_Default`; the in-repo precedent uses `_QuickTime`.
- `item.timebase` is read unretained from a `nonatomic` property. Low risk, the same as in-repo
  code; reading into a retained local would be tidier.

`step2-current-date.diff`:
- `-currentDate` calls `currentMediaTime` a second time, which causes the `start_date` jitter
  the doc itself notes.
- When the media time is <= 0, `player_get_info.mm:76` does not subtract what `-currentDate`
  added (µs to ms error).
- It adds a private queue, an observer and blocking reads on that queue for a field with no
  tvOS consumer.

## Changes to make to the proposal (priority order)

1. Rewrite the cause and effect (sections 1 and 3):
   - The blocks follow AVPlayer rate changes around seeks and at startup.
   - The visible cost is the startup HAVE_ENOUGH delay and tasks queued behind a block, not
     the freeze after a seek.
   - Relabel the 599 ms example as a startup block.
2. Before claiming GetInfo is non-blocking, measure `duration`, `status`, `timeControlStatus`,
   `rate` and `volume` as the first read. Plan to cache them if they block.
3. Use `start_date = 0` (option B) unless a consumer turns up in `cobalt/internal`. Keep option
   A as a follow-up.
4. Put the dropped-seek clears and the clamp at 0 into the step 1 sketch.
5. Keep returning the seek target until the timebase reaches it. Cite `AVSBSynchronizer` as the
   platform precedent and match its `QuickTime` rounding.
6. Document how a `finished=NO` on the latest seek is handled, and the timebase lag after a
   pause.
7. Tests:
   - startup and a slow seek with the rate set to 1 before the seek completes (the long regime,
     never measured with the timebase);
   - pause/play without a seek;
   - make the startup HAVE_ENOUGH delay the pass/fail metric, not only the SLOW line count;
   - a superseded seek and a pre-init dropped seek with a non-zero target;
   - the same set on a real Apple TV, plus a FairPlay stream.
8. Cite the `nomainct` logs as the control that rules out tracing artifacts.
9. Fix the small errors in rows 8 and 19.

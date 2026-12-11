# Issue 1: seek-to-end and paused-seek gates

- Date: 2026-12-10.
- Spec: `ISSUE-1-FLUSH-PLAN.md` sections 5, 7.2 and 8. Follows `ISSUE-1-IMPLEMENTATION.md` section 9
  ("Seek to the end: no page case, not run").
- Branch `wip/issue-1-starboard-renderer-flush-no-have-nothing`, HEAD `b448c4ea45fe7`, with the
  uncommitted `[ABHIJEET][SEEK]` tracing (10 files) in every build. Nothing was committed, pushed,
  stashed, reset or checked out.
- Scratch: `/private/tmp/claude-501/s/861199886679/scratchpad/seekend/` (build logs, raw run logs,
  `fix-sr.patch`, `tracing-sr-{before,after}.patch`, `analysis-{sim,sim-base,device}.txt`).

## 1. What was built

| File | What |
|---|---|
| `/Users/abhijeet/Desktop/upstream-v1/test-pages/hls-urlplayer/seek-end-test.html` | New page. One case per launch, `?case=NAME&src=URL` |
| `seek-investigation-20261209/seekend/measure_end.sh` | Simulator wrapper, adapted from `impl/measure.sh` and `run_url.sh`. `measure_end.sh <tag> [cases]`, 3 launches per case, logs to `runs/seekend-<tag>-<case>-<n>.log` |
| `seek-investigation-20261209/seekend/measure_end_dev.sh` | Apple TV wrapper, adapted from `impl-device/measure_dev.sh` and `run_dev.sh` (pages on `192.168.1.6:18080`) |
| `seek-investigation-20261209/seekend/analyze_end.py` | Per-log summary: page RESULT fields, page event order, bridge status sequence, tracing counts in the test window |

No existing page or script was edited.

Page cases. Stream: `streams/x36xhzz/x36xhzz.m3u8`, the one `hls-seek-ticket-test.html` and the
probe use. Its media playlist sums to 634.6 s, and the page read `duration=634.6` in every run.

| Case | Setup | Seek(s) | Pass |
|---|---|---|---|
| `endplay` | playing | `duration` | leaves `seeking` (`seeked` and/or `ended`) within 10 s |
| `nearplay` | playing | `duration - 0.2` | same |
| `endpaused` | paused 1 s | `duration` | same |
| `nearpaused` | paused 1 s | `duration - 0.2` | same |
| `pausedmid` | paused 1 s | `round(duration / 2)` = 317 | `seeked` with readyState >= 3 within 10 s |
| `endthenmid` | playing | `duration`, then 30 ms later 317 | `seeked` at 317 with readyState >= 3, not seeking, `ended` false |

`SEEKED_TIMEOUT_MS = 10000` and the 30 ms gap are the values of `hls-seek-ticket-test.html`. Each
run waits for the first `playing` plus 1.5 s, records every `seeking`, `seeked`, `ended`, `pause`,
`playing`, `waiting`, `canplay`, `canplaythrough` and `error` event as a `TL +Nms event ...` line
(time since the first seek, currentTime, readyState, seeking, ended, paused), keeps recording for
3 s after the verdict, then prints one `RESULT case=... PASS|FAIL ...` line and `Summary:`.

## 2. Code prediction: EOS after a seek on the URL player

Line numbers are at HEAD (no tracing). The working-tree lines in the logs are shifted by the tracing.

1. **A seek always gets a Presenting for its ticket, unless a newer seek supersedes it.**
   `setCurrentMediaTime` (`application_player.mm:653`) calls `seekToTime:...completionHandler:`
   (`:672`). The handler returns only if `seekTicket != strongSelf->_ticket` (`:681`), that is, when
   a newer seek has replaced it. Otherwise it reports Presenting (`:690`), whatever `finished` is.
   AVFoundation calls the completion handler of every seek, with `finished = NO` when interrupted
   (Apple docs for `seekToTime:toleranceBefore:toleranceAfter:completionHandler:`; matches the
   `finished=0` completions in the `endthenmid` logs below). The only seeks with no Presenting are
   the two drops: "not ready to play" (`:653-664`) and "not initialized yet" (`:695-712`), which
   spec section 5 and REPORT B10 found unreachable from Chromium. Neither depends on the seek target.
2. **EOS is reported separately and does not replace Presenting.** `AVPlayerItemDidPlayToEndTime`
   (`:375-376`) runs `playerItemDidReachEnd` (`:412-413`), which reports EndOfStream with the current
   `_ticket` (`:785`). Nothing in the seek completion checks for end of stream, so a seek to the end
   gets both Presenting and EndOfStream, in either order.
3. **The bridge passes both** when the ticket is current (`sbplayer_bridge.cc:1232`).
4. **The renderer reorders them.** Presenting posts `OnBufferingStateChange(HAVE_ENOUGH)`
   (`starboard_renderer.cc:1300-1306`), but EndOfStream calls `client_->OnEnded()` directly
   (`:1313-1314`). So when Presenting and EndOfStream come back to back, `OnEnded` reaches the
   pipeline before HAVE_ENOUGH.
5. **Ended during a seek does not end the seek and does not block it.** The pipeline is already
   `kPlaying` after `StartPlayingFrom` (`pipeline_impl.cc:1084`), so `RendererWrapper::OnEnded`
   (`:757-761`) forwards it. `WebMediaPlayerImpl::OnEnded` (`web_media_player_impl.cc:2037-2050`) sets
   `ended_` and, if not paused, calls `TimeChanged()`. With readyState 1, `TimeChanged` does not call
   `FinishSeek` (`html_media_element.cc:3858`), but `EndedPlayback` (`:4035`) is true, so it fires
   `pause` and `ended` (`:3895`) while still seeking. The seek then ends on the HAVE_ENOUGH, as for
   any seek (`web_media_player_impl.cc:2344`, "Blink expects a timeChanged() in response to a seek()").
6. **What the flush HAVE_NOTHING did here before the fix.** It is posted in `Flush`, before the
   pipeline seek completes, so `IsPendingSeek()` is true and WMPI drops it
   (`web_media_player_impl.cc:2299`) in the "early" race. It could only rescue a seek in the "late"
   race (spec section 5).

Prediction: no stuck seek at or near the end on the URL player, with or without the fix, because the
seek's own Presenting always follows. EOS may come before or after Presenting, and Blink may fire
`ended` while still seeking, but `seeked` still comes on HAVE_ENOUGH. The spec 8 risk needs a seek
with no Presenting at all, which (1) rules out except for the two unreachable drops.

## 3. Builds and the baseline

| Build | How | Result |
|---|---|---|
| Fix, simulator | `ninja -C out/tvos-arm64-simulator_qa -n cobalt`: "no work to do" | used as is (`cobalt` dated Dec 10 19:32:16) |
| Base, simulator | `git apply -R` of `git show HEAD -- media/starboard/starboard_renderer.cc` (applied cleanly, no 3-way needed), then `ninja ... cobalt -j14` | rc 0, 6 steps incl. `starboard_renderer.o` (`build-sim-base.log`) |
| Restore | `git apply` of the same patch | `git diff HEAD --stat`: `10 files changed, 449 insertions(+), 1 deletion(-)`. `git diff HEAD -- media/starboard/starboard_renderer.cc` is byte-identical to the copy saved before (`cmp` of `tracing-sr-before.patch` and `tracing-sr-after.patch`); its only non-`ABHIJEET` lines are the tracing's own `#include <time.h>` and `ABH_US()` macro |
| Fix, simulator, rebuilt | `ninja ... cobalt -j14` after the restore | rc 0, then `ninja -n`: "no work to do" (`build-sim-restore.log`) |
| Fix, Apple TV | `ninja -C out/tvos-arm64-device_qa cobalt -j50` after the restore | rc 0, recompiled `starboard_renderer.o` (mtime only) (`build-device.log`) |

While the base build was in place the base diff showed the old `if (buffering_state_ != ...)` block
with the `PostTask`, and the base logs show it running: `OnBufferingStateChange (posted task runs)
state=0` once per seek (table below). Base runs were on the simulator only; the task did not ask for
a device base.

## 4. Results

Fix = HEAD plus tracing. Base = the same with the flush `PostTask` put back. Each cell is 3 launches.
Times are ms from the first `currentTime =` set to the page event. rs = readyState in the page event.

### 4.1 Page results

| Case | Target | Sim fix | Sim base | Apple TV fix |
|---|---|---|---|---|
| endplay | 634.6 | 3/3 PASS | 3/3 PASS | 3/3 PASS |
| nearplay | 634.4 | 3/3 PASS | 3/3 PASS | 3/3 PASS |
| endpaused | 634.6 | 3/3 PASS | 3/3 PASS | 3/3 PASS |
| nearpaused | 634.4 | 3/3 PASS | 3/3 PASS | 3/3 PASS |
| pausedmid | 317 | 3/3 PASS | 3/3 PASS | 3/3 PASS |
| endthenmid | 634.6 then 317 | 3/3 PASS | 3/3 PASS | 3/3 PASS |

54 of 54 PASS. No run was still seeking at the 10 s timeout. Every run ended with `seeking=false`.

### 4.2 Timing, readyState and event order

`seeked` ms and `ended` ms are per run (run 1, 2, 3).

| Case | Target | `seeked` ms | rs at `seeked` | `ended` ms (rs) | Page event order |
|---|---|---|---|---|---|
| endplay | sim fix | 80, 93, 83 | 3, 3, 3 | 80, 93, 83 (rs 1) | seeking, waiting, pause(rs1), ended(rs1), seeked(rs3), canplay, ended(rs3) |
| endplay | sim base | 93, 60, 82 | 3, 3, 3 | 93, 60, 82 (rs 1) | same as fix |
| endplay | device | 421, 292, 164 | 3, 3, 3 | 420 (1), 295 (3), 163 (1) | runs 1, 3: as sim; run 2: seeking, waiting, seeked(rs3), canplay, playing, pause, ended(rs3) |
| nearplay | sim fix | 161, 160, 150 | 3, 3, 3 | 348, 350, 340 (rs 3) | seeking, waiting, seeked(rs3), canplay, playing, pause, ended(rs3) |
| nearplay | sim base | 165, 155, 148 | 3, 3, 3 | 354, 346, 337 (rs 3) | same as fix |
| nearplay | device | 300, 176, 364 | 3, 3, 3 | 512 (3), 175 (1), 560 (3) | runs 1, 3: as sim; run 2: seeking, waiting, pause(rs1), ended(rs1), seeked(rs3), canplay, ended(rs3) |
| endpaused | sim fix | 46, 51, 46 | 3, 3, 3 | 46, 51, 46 (rs 3) | seeking, seeked(rs3), canplay, ended(rs3) |
| endpaused | sim base | 42, 47, 57 | 3, 3, 3 | 43, 47, 58 (rs 3) | same as fix |
| endpaused | device | 264, 218, 207 | 3, 3, 3 | 264, 219, 207 (rs 3) | same as sim |
| nearpaused | sim fix | 122, 125, 124 | 3, 3, 3 | none | seeking, seeked(rs3), canplay |
| nearpaused | sim base | 121, 121, 119 | 3, 3, 3 | none | same |
| nearpaused | device | 321, 269, 251 | 3, 3, 3 | none | same |
| pausedmid | sim fix | 88, 86, 95 | 3, 3, 3 | none | seeking, seeked(rs3), canplay |
| pausedmid | sim base | 87, 93, 88 | 3, 3, 3 | none | same |
| pausedmid | device | 105, 118, 220 | 3, 3, 3 | none | same |
| endthenmid | sim fix | 147, 105, 141 | 3, 3, 3 | none | seeking, waiting, seeking, seeked(rs3) at 317, canplay, playing |
| endthenmid | sim base | 147, 132, 145 | 3, 3, 3 | none | same |
| endthenmid | device | 245, 414, 494 | 3, 3, 3 | none | same |

Final state: the end cases finish at `currentTime=634.600` (`634.400` for `nearpaused`),
`ended=true paused=true` (`ended=false` for `nearpaused`). `pausedmid` at 317, paused. `endthenmid`
at about 319.8 to 319.95, playing, `ended=false`.

Notes:

- `ended` while still seeking (`pause` and `ended` at rs 1 with `seeking=true`, then `seeked` at rs 3
  and a second `ended`) is in all 6 sim `endplay` runs, fix and base alike, and in 3 of the 6 device
  playing end runs. It is the reordering of section 2 (4) and (5), not a change from the fix.
- In `endpaused`, `ended` comes after `seeked` even when EOS is first, because WMPI does not call
  `TimeChanged()` from `OnEnded` while paused (`web_media_player_impl.cc:2037-2050`).
- `nearpaused` gets no EOS at all (paused 0.2 s before the end). `nearplay` gets EOS about 190 ms
  after `seeked`, by playing to the end.

### 4.3 Bridge order and tracing counts

Counts are over the 3 runs of each cell, from the first `JS sets currentTime` line. "Order" is the
bridge `OnPlayerStatus ACCEPTED` sequence for the test seek's ticket.

| Case | Target | Order (Presenting vs EOS) | completion `finished=1` / `=0` | `playerItemDidReachEnd` | renderer `EndOfStream` | flush `posted task runs) state=0` | `HANDLED state=0` | `IGNORED (IsPendingSeek) state=0` | `FinishSeek ready_state=2` / `>=3` |
|---|---|---|---|---|---|---|---|---|---|
| endplay | sim fix | Pres then EOS x3 | 3 / 0 | 3 | 3 | 0 | 0 | 0 | 0 / 3 |
| endplay | sim base | Pres then EOS x3 | 3 / 0 | 3 | 3 | 3 | 0 | 3 | 0 / 3 |
| endplay | device | EOS then Pres x2, Pres then EOS x1 | 3 / 0 | 3 | 3 | 0 | 0 | 0 | 0 / 3 |
| nearplay | sim fix | Pres then EOS x3 | 3 / 0 | 3 | 3 | 0 | 0 | 0 | 0 / 3 |
| nearplay | sim base | Pres then EOS x3 | 3 / 0 | 3 | 3 | 3 | 0 | 3 | 0 / 3 |
| nearplay | device | EOS then Pres x1, Pres then EOS x2 | 3 / 0 | 3 | 3 | 0 | 0 | 0 | 0 / 3 |
| endpaused | sim fix | Pres then EOS x3 | 3 / 0 | 3 | 3 | 0 | 0 | 0 | 0 / 3 |
| endpaused | sim base | Pres then EOS x3 | 3 / 0 | 3 | 3 | 3 | 0 | 3 | 0 / 3 |
| endpaused | device | EOS then Pres x3 | 3 / 0 | 3 | 3 | 0 | 0 | 0 | 0 / 3 |
| nearpaused | sim fix | Pres, no EOS | 3 / 0 | 0 | 0 | 0 | 0 | 0 | 0 / 3 |
| nearpaused | sim base | Pres, no EOS | 3 / 0 | 0 | 0 | 3 | 0 | 3 | 0 / 3 |
| nearpaused | device | Pres, no EOS | 3 / 0 | 0 | 0 | 0 | 0 | 0 | 0 / 3 |
| pausedmid | sim fix | Pres, no EOS | 3 / 0 | 0 | 0 | 0 | 0 | 0 | 0 / 3 |
| pausedmid | sim base | Pres, no EOS | 3 / 0 | 0 | 0 | 3 | 0 | 3 | 0 / 3 |
| pausedmid | device | Pres, no EOS | 3 / 0 | 0 | 0 | 0 | 0 | 0 | 0 / 3 |
| endthenmid | sim fix | first ticket: no Pres; second: Pres, no EOS | 3 / 3 | 0 | 0 | 0 | 0 | 0 | 0 / 3 |
| endthenmid | sim base | same | 3 / 3 | 0 | 0 | 3 | 0 | 3 | 0 / 3 |
| endthenmid | device | same | 3 / 3 | 0 | 0 | 0 | 0 | 0 | 0 / 3 |

- No `OnPlayerStatus DROPPED` line in any test window.
- In the base runs the flush HAVE_NOTHING ran once per seek and was always ignored by
  `IsPendingSeek` (the "early" race), so in these 27 base runs it never reached Blink and never
  rescued a seek. The fix and the base differ only in that line; the page results, the event order
  and the `seeked` times match.
- In `endthenmid` the seek to the end is superseded before AVPlayer reaches the end: its completion
  has `finished=0` and the newer ticket, so no Presenting (`application_player.mm:681`), and no
  `playerItemDidReachEnd` in any run. No stale EOS reached the element.

### 4.4 Stuck seeks

None. No run was still seeking at the 10 s timeout, and the longest time to `seeked` was 494 ms
(device `endthenmid` run 3).

Closest case, EOS before Presenting, device `endpaused` run 1 (`runs/seekend-device-endpaused-1.log`,
trimmed):

```
[SeekEndTest]   TL +0ms JS sets currentTime = 634.600
SbPlayerBridge::OnPlayerStatus ACCEPTED state=1 ticket=5 cur=5
[SeekEndTest]   TL +3ms event seeking  currentTime=634.600 readyState=1 seeking=true ended=false paused=true
application_player.mm(560)] playerItemDidReachEnd ticket=5 mono_us=24015362139
application_player.mm(855)] seekToTime completion finished=1 target_us=634600000 start_ticket=5 cur_ticket=5 ... mono_us=24015362242
SbPlayerBridge::OnPlayerStatus ACCEPTED state=3 ticket=5 cur=5
StarboardRenderer::OnPlayerStatus EndOfStream
SbPlayerBridge::OnPlayerStatus ACCEPTED state=2 ticket=5 cur=5
StarboardRenderer::OnBufferingStateChange (posted task runs) state=1 current buffering_state_=1
WMPI::OnBufferingStateChange HANDLED state=1 ready_state=1 should_notify_time_changed=1 media_time=634.6 s
HTMLMediaElement::FinishSeek -> queue seeked ready_state=3 current_playback_position=634.6
[SeekEndTest]   TL +264ms event seeked  currentTime=634.600 readyState=3 seeking=false ended=true paused=true
[SeekEndTest]   TL +264ms event ended  currentTime=634.600 readyState=3 seeking=false ended=true paused=true
```

(State numbers: 1 Prerolling, 2 Presenting, 3 EndOfStream. Buffering state 1 is HAVE_ENOUGH.)
AVPlayer posted `DidPlayToEndTime` 103 us before the seek completion. The completion still reported
Presenting for ticket 5, so the seek ended at rs 3.

## 5. Conclusion

- **The spec 8 EOS risk does not happen on the URL player.** In 30 end-case runs with the fix (5
  cases x 3 runs, sim and device: at and 0.2 s before the end, playing and paused, plus a superseded
  seek to the end),
  every seek left `seeking` with `seeked` at readyState 3, within 46 to 494 ms. AVPlayer reports
  EndOfStream after a seek to the end (sim 9 of 9, device 9 of 9 for the cases that reach the end),
  but the seek completion always reports Presenting for the same ticket too, as the code predicts
  (`application_player.mm:672-690`).
- **EOS before Presenting happens and is harmless.** On the Apple TV EOS came first in 6 of 9 end runs
  (`playerItemDidReachEnd` 35 to 124 us before the seek completion, from the `mono_us` values in
  the app lines). The seek still ended on the Presenting's HAVE_ENOUGH. A
  stuck seek needs a seek with no Presenting at all, which the URL player does only for the two drops
  that Chromium does not reach (spec section 5).
- **No regression against the base.** Simulator fix and base give the same pass counts, event order
  and readyState at `seeked` for all six cases. In the base the flush HAVE_NOTHING was ignored as
  `IsPendingSeek` in all 18 runs, so it was not what ended these seeks before the fix either.
- **Paused-seek gate:** passes. `pausedmid`, `nearpaused` and `endpaused` all got `seeked` at
  readyState 3 (`FinishSeek ready_state=3`), on the simulator and the device.
- **Pre-existing, not from the fix:** for a seek to the end while playing, the element fires `pause`
  and `ended` at readyState 1 while `seeking` is still true, then `seeked` and a second `ended`. It is
  in the base too. Cause: `StarboardRenderer` posts HAVE_ENOUGH but calls `OnEnded()` directly
  (`starboard_renderer.cc:1300-1314`). Worth a note to reviewers; out of scope here.

## 6. Limits and UNVERIFIED

- One stream (clear HLS, 634.6 s, ends on a 4.6 s segment). Other streams, FairPlay content and live
  streams are UNVERIFIED.
- No device base run (not requested). The device fix results match the simulator fix results, and
  the base equals the fix on the simulator, so no device difference is expected, but it is UNVERIFIED.
- The non-URL SbPlayer path is not covered by this page (spec 7.4). Whether a non-URL port reports
  EndOfStream after a seek without Presenting stays UNVERIFIED (spec 9 item 2, for those ports).
- AVFoundation always calling the completion handler is from Apple's documentation and the 54 runs,
  not from source.

## 7. Cleanup

- Test server on `192.168.1.6:18080` started for the device runs and stopped afterwards. The
  existing simulator servers on `127.0.0.1:8080` and `:8090` were used and left running as found.
- The simulator got the base `cobalt.app` for the base runs; the restored fix build was reinstalled
  afterwards. Only `dev.cobalt.tvos` was installed; `nplb.app`
  (`org.chromium.ost.chrome.unittests.dev`) was not replaced. Simulator shut down.
- The Apple TV has the fix build (HEAD plus tracing) installed.
- `git status`: the same 10 modified tracked files as at the start; `git diff HEAD --stat` 449
  insertions, 1 deletion.

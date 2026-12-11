# Seek in the tvOS URL player (Cobalt C27, branch main_dec_9): investigation

Line numbers are for the unmodified HEAD of `main_dec_9`. My tracing logs shift
the working-tree lines; the patch is in `seek-tracing-logs.patch`. Run logs are in
`runs/`. Times written as `...507660` are the `mono_us` (CLOCK_UPTIME_RAW) values
printed in those logs.

Buffering-state numbers in my logs: `0` = BUFFERING_HAVE_NOTHING, `1` = BUFFERING_HAVE_ENOUGH.
SbPlayerState numbers: `1` = Prerolling, `2` = Presenting.

All runs are on the simulator. There are no device runs: `out/tvos-arm64-device_qa/args.gn`
is empty, so that out dir has no `cobalt` target. Device evidence comes only from
the YouTube log you supplied.

Totals below cover the 10 seek-case logs (`sim-single*`, `sim-double*`, `sim-triple`,
33 page runs), unless a section names one log. Section F lists the follow-up runs
that confirmed or ruled out the items that were open in the first pass.

## 1. Summary

| # | Issue | Where | User-visible effect | Sev | Status |
|---|---|---|---|---|---|
| 1 | `StarboardRenderer::Flush` sends BUFFERING_HAVE_NOTHING up to the pipeline. When it arrives after `OnPipelineSeeked`, WMPI sets readyState=2 and HTMLMediaElement finishes the seek. | `media/starboard/starboard_renderer.cc:436-443` | `seeked` fires at readyState 2 while the platform is still seeking (YouTube: 19 ms vs 872 ms). | High | VERIFIED (device log + sim) |
| 2 | The order of that HAVE_NOTHING and `OnPipelineSeeked` is a race. | `serial_runner.cc:38`, `url_player_demuxer.cc:121` vs `starboard_renderer.cc:440` | Issue 1 hits some seeks and not others (sim: 15 of 61 `seeked` events were early at readyState 2). | High | VERIFIED (both orders in one run) |
| 3 | A superseded AVPlayer seek reports Presenting with the newer seek's ticket. The handler reads `_ticket` at completion time and ignores `finished`. | `starboard/tvos/shared/media/application_player.mm:636-641`, `:719` | `seeked` and `playing` arrive before the platform reaches the final target. The final seek gets 2 HAVE_ENOUGH. | High | VERIFIED (21/21 cancelled seeks relabelled; 19 accepted, 2 dropped) |
| 4 | `SbPlayerGetInfo` reads `AVPlayer.currentTime` / `currentItem.currentDate` on the StarboardRenderer thread, and these block for 30-70 ms after every seek and 400-600 ms after rate=1. | `starboard/tvos/shared/media/player_get_info.mm:51-52, 71`; `application_player.mm:589, 660` | The StarboardRenderer thread stalls, so status callbacks, buffering posts and mojo calls wait. currentTime sits still after `seeked`: 737-939 ms when AVPlayer is slow, 210-259 ms when fast (see F). | High | VERIFIED on sim; device 40 ms in YouTube log |
| 5 | Rate and volume are applied to AVPlayer on the calling thread, while the seek is queued to the main queue. The two are not ordered. | `application_player.mm:566-583` vs `:646`; `sbplayer_bridge.cc:541-555`; `pipeline_impl.cc:1082` | rate=1 is set while a seek is in flight, concurrently with `seekToTime:`. Possible brief play from the old position. | Low | Ordering VERIFIED by code + timestamps. Visible effect not observed: AVPlayer rate was 0 at all 15 `seekToTime:` issues (see F) |
| 6 | After a false HAVE_ENOUGH, `StarboardRenderer::GetMediaTime` returns the AVPlayer time. On device, AVPlayer keeps reporting the pre-seek time while seeking, so PipelineImpl's clamp could pin currentTime at the old position. | `starboard_renderer.cc:591-593`, `pipeline_impl.cc:1552` | currentTime stuck at the old position after `seeked`. | High if real | Device: UNVERIFIED. Sim: WRONG (not reproducible) |
| 7 | A seek before Initialized, or while AVPlayer is not ready, is dropped with no status ever reported. | `application_player.mm:625-630, 649-653` | Would hang the seek. Not reachable from the Chromium path (see B10). | Low | VERIFIED code; unreachable VERIFIED by run (F) |
| 8 | `Flush` returns without running `flush_cb` when `player_bridge_` is null. | `starboard_renderer.cc:425-427` | Pipeline seek would hang. | Low | Not hit in 19 runs (new ERROR log); unreachable in practice by code read |
| 9 | Platform stalls (Prerolling from `playbackStalled`) are ignored by StarboardRenderer, so no underflow is ever reported. | `starboard_renderer.cc:1299-1300`; `application_player.mm:389-391` | No `waiting` / readyState drop during rebuffering; currentTime frozen with readyState 3. | Medium | VERIFIED (forced-stall run, see F) |
| 10 | AVPlayerItem notifications (stalled, end) may arrive on any thread and call `updatePlayerState`, which writes `_playerState`, `_errorOccurred`, `_frameWidth/_frameHeight` and reads `_ticket` without a lock. | `application_player.mm:389-395, 702-727`; SDK `AVPlayerItem.h:23` | Data race if a notification arrives off main. | Low | Code + SDK VERIFIED; observed on main in 2/2 (stall, end), off-main not observed |
| 11 | `currentMediaTime` converts through `float`. | `application_player.mm:593` | Precision is about 0.5 ms at 4438 s and 7.8 ms at 24 h. | Low | VERIFIED (arithmetic) |
| 12 | Found later (2026-12-10, Apple TV, during the issue 4 work). After a fast AVPlayer seek completes (216-264 ms) and Presenting is reported, AVPlayer does not start playing for another 1.05-2.35 s, although the rate is 1 and the target is inside the reported buffered range. The wrapper reports Presenting on seek completion, not when AVPlayer actually plays. | `application_player.mm` seek completion handler; AVPlayer `timeControlStatus` (not traced yet) | currentTime frozen at the seek target for 1-2 s after `seeked` and `playing` (3 of 27 device page runs on `d6c0ecd7cfd7a`). | Medium | Observed on device; cause UNKNOWN. See `GETINFO-FIX-REBASE.md` section 5 and `PRIORITIES.md` |

Status after the fixes (2026-12-11, see `PRIORITIES.md` and `BRANCHES.md`):
issues 1 and 2 fixed by `b448c4ea45fe7`; issue 3 by PR 14549 (`7d6796801b4fa`); issue 4 by
`b67c12d397842`, `706b91b7be800` and `d6c0ecd7cfd7a`; issue 6 (confirmed on device) fixed by the
issue 4 commits; issue 11 fixed by `b67c12d397842` (`CMTimeConvertScale`, no `float`). Open:
5, 7, 8, 9, 10 and 12.

WRONG suspicions, kept on purpose:

| Suspicion | Why it is wrong |
|---|---|
| The 40 ms gap in the YouTube log is the main thread busy in `seekToTime:`. | `seekToTime:` returns in 33-669 us in every run. With no `currentTime` call on main, main goes from dispatch to `seekToTime:` in under 0.2 ms (`sim-single-nomainct.log`). The block is in the background `currentTime`/`currentDate`. |
| The cancelled seek's completion runs on some AVFoundation queue, after the new seek. | It runs on main (107/107 completions `main=1`), synchronously inside the new `seekToTime:` call: the `finished=0` line is logged before "seekToTime returned" for the new seek (`sim-double.log`, run 1). |
| PipelineController coalesces overlapping seeks, so only the last reaches the platform. | A pipeline seek completes in about 2-4 ms, so seeks 30 ms apart, and even two in the same task, all reach `SbPlayerSeek` (double: 2 of 2 per run, triple: 3 of 3). |
| On the simulator, currentTime shows a stale position after `seeked`. | Not observed. AVPlayer.currentTime jumps to the target as soon as `seekToTime:` is called, and there are 0 `CLAMPED` lines in any run. The freeze the page reports is a stuck value at the target, not a stale position (issue 4). |
| Early `seeked` only happens with overlapping seeks. | It happens on single seeks too: 3 of 6 in `sim-single.log`, and in the YouTube log. |
| Rate set during a seek makes AVPlayer start the seek while playing from the old position (issue 5). | `rate_at_issue=0` for all 15 seeks measured: `PrepareForSeek` pauses AVPlayer before the seek reaches main (F). The ordering bug is real; this effect is not. |
| The long freeze after `seeked` is a fixed cost of the Cobalt code path. | Its length follows AVPlayer's own seek latency (618-786 ms in one session, 113-138 ms in another). The Cobalt-side baseline is about 220-260 ms (F). |
| The "missing" 390-400 s segments in the local stream cause a stall. | Playback ran straight through 383-413 s; the playlist is 634.6 s, 64 segments (`sim-watch-stall.log`). |
| My first run (`case=single`, all PASS) was valid. | WRONG run: the simulator had an older 16:28 build under bundle id `abhijeet.tvos...`, carrying someone else's logging. The new build is `dev.cobalt.tvos`. That run is discarded. |

## 2. Answers

### A. One seek

**1. Walk.** Example: `sim-single.log`, run 1, seek 501.3 to 100.

1. Blink main thread: `HTMLMediaElement::setCurrentTime` calls `Seek`, which queues `seeking` and calls `WebMediaPlayerImpl::Seek` (`...504836`).
2. `DoSeek` drops readyState to 1, sets `seeking_` and `seek_time_`, and calls `PipelineController::Seek`. That sets `pending_seek_except_start_` (`pipeline_controller.cc:72`), and `Dispatch` calls `PipelineImpl::Seek` (`pipeline_controller.cc:318`).
3. `PipelineImpl::Seek` sets `seek_time_` (main), resets `last_media_time_` (`pipeline_impl.cc:1386`), and posts to the media thread.
4. `RendererWrapper::Seek` runs a SerialRunner: `Renderer::Flush`, then `Demuxer::Seek` (`pipeline_impl.cc:420-433`).
5. `StarboardRendererClient`/`MojoRenderer::Flush` crosses mojo to `MojoRendererService::Flush`, then `StarboardRendererWrapper::Flush`, then `StarboardRenderer::Flush` on the StarboardRenderer sequence (tid 87555).
6. `Flush` calls `SbPlayerBridge::PrepareForSeek`, which does `++ticket_` (6) and `SbPlayerSetPlaybackRate(0)`. That reaches `applicationPlayer.playbackRate=0` directly on tid 87555 (`...506043`).
7. `Flush` then posts HAVE_NOTHING and runs `flush_cb`, and the ack goes back over mojo.
8. Renderer media thread: `MojoRenderer::OnFlushed` (`...506692`). SerialRunner posts `UrlPlayerDemuxer::Seek`, which posts its callback, which posts `CompleteSeek`.
9. `CompleteSeek` calls `StartPlayingFrom(100)` (mojo) and `SetPlaybackRate(rate)` (mojo), and posts `OnSeekDone` to main (`...506806`).
10. Service side: `StarboardRenderer::StartPlayingFrom` sets `seek_time_`, then `SbPlayerBridge::Seek` does `++ticket_` (7) and calls `SbPlayerSeek(100 s, 7)`. `player_seek.mm:28-33` takes the URL branch: `[SBDApplicationPlayer seekTo:ticket:]` dispatches async to the main queue (`...507493`) and returns (`...507601`).
11. Main queue: `_ticket` 5 to 7 (`...507628`), then `setCurrentMediaTime` reports Prerolling(7) and calls `seekToTime:` with zero tolerance.
12. Main: `PipelineImpl::OnSeekDone` (`...507277`), then `PipelineController::OnPipelineStatus`, `Dispatch`, `seeked_cb`, and `WMPI::OnPipelineSeeked` (`...507660`). This clears `seeking_` and sets `should_notify_time_changed_`.
13. Main: the flush HAVE_NOTHING arrives (`...507749`). WMPI handles it, readyState goes to 2, and `HTMLMediaElement::FinishSeek` queues `seeked` (`...507908`). This is issue 1.
14. AVPlayer completion on main: `finished=1` (`...607414`). Then `updatePlayerState(Presenting, 7)` → `PlayerStatusCB` → PostTask → `SbPlayerBridge::OnPlayerStatus` ACCEPTED → `StarboardRenderer::OnPlayerStatus` → posts HAVE_ENOUGH.
15. That goes over mojo to `MojoRenderer`, then `PipelineImpl` (posted to main), then WMPI, where readyState goes to 3 and `TimeChanged()` is called. `seeked` was already sent 100 ms earlier.

**2. When `seeked` should fire.** By Chromium's contract it should fire when the renderer reports HAVE_ENOUGH after the pipeline seek completes. WMPI sets `should_notify_time_changed_` in `OnPipelineSeeked` (`web_media_player_impl.cc:1833`) and calls `TimeChanged()` only on HAVE_ENOUGH (`:2347`), with readyState 3 or 4.

That is not what happens. HTMLMediaElement also finishes a seek on any readyState of 2 or more (`html_media_element.cc:2327`), and the flush HAVE_NOTHING produces readyState 2.

- YouTube log: `seeked` queued at 19.0 ms (readyState 2). AVPlayer completed at 872.5 ms. That is 853 ms early.
- Simulator: early `seeked` in 15 of 61 `seeked` events.

**3. "Seek done" vs data ready.** `PipelineImpl` "seek done" (`OnSeekDone`, `pipeline_impl.cc:1756`) only means flush and demuxer seek are done and `StartPlayingFrom` has been issued (`:1075-1087`). The signal for "data is ready at the new position" is the renderer's next BUFFERING_HAVE_ENOUGH.

StarboardRenderer mostly honours this split. HAVE_ENOUGH is posted only on Presenting (`starboard_renderer.cc:1301-1306`). But it breaks the split in two ways:
- It also sends a HAVE_NOTHING after flush (issue 1).
- It treats any accepted Presenting as "ready", including the relabelled one from a cancelled seek (issue 3).

**4. What Flush reports.** `StarboardRenderer::Flush` posts BUFFERING_HAVE_NOTHING to its client if the state was not already HAVE_NOTHING (`:437-443`). The pattern matches `VideoRendererImpl::Flush` (`video_renderer_impl.cc:110-116`). But the client differs:
- `VideoRendererImpl`'s client is `RendererImpl`. While `RendererImpl` is flushing, `WaitingForEnoughData()` returns false (`renderer_impl.cc:812-815`), so the HAVE_NOTHING is absorbed and never reaches the pipeline.
- `RendererImpl::Flush` itself never reports HAVE_NOTHING to its client.
- `StarboardRenderer`'s client is the pipeline (through `MojoRendererService`, `MojoRenderer`, `StarboardRendererClient` and `RendererWrapper`). Nothing absorbs the message.

The "why" is most likely that the pattern was copied from `VideoRendererImpl` (UNVERIFIED intent). The effect is that the pipeline receives an underflow notification that Chromium's renderers never send during a seek.

**5. Thread and path of each buffering message, and their order.**

Paths:
- HAVE_NOTHING (flush): StarboardRenderer sequence, PostTask (`:440`), then `client_->OnBufferingStateChange`, then `MojoRendererService`, which sends on `AssociatedRemote<RendererClient>` (`mojo_renderer_service.h:130`). The associated interface shares the pipe with the Flush reply and is sent after it.
- Renderer side: `MojoRenderer::OnBufferingStateChange` (media thread), then `StarboardRendererClient`, then `RendererWrapper::OnBufferingStateChange`, which PostTasks to main (`pipeline_impl.cc:932-939`).
- HAVE_ENOUGH: main queue (AVPlayer completion), then PostTask to the StarboardRenderer sequence (`sbplayer_bridge.cc:1418-1430`), then `OnPlayerStatus`, then PostTask (`:1303`), then the same mojo path.
- `OnSeekDone`: renderer media thread. After `OnFlushed` there are 3 posted hops: SerialRunner `RunOnTaskRunner` (`serial_runner.cc:38`), `UrlPlayerDemuxer::Seek` (`url_player_demuxer.cc:121`), then `RunOnTaskRunner` again before `CompleteSeek`. `CompleteSeek` then PostTasks `OnSeekDone` to main.

Order: HAVE_NOTHING needs 1 hop on the service thread after the ack. `OnSeekDone` needs 3 hops on the renderer media thread after the ack. Nothing orders the two, so the order is not guaranteed. Both orders appear:
- HAVE_NOTHING after `OnPipelineSeeked`, so it is handled and `seeked` fires at readyState 2: YouTube log (18.0 ms), `sim-single.log` runs 1 and 3 (seek to 100).
- HAVE_NOTHING before, so it is IGNORED and `seeked` waits for HAVE_ENOUGH (readyState 3): `sim-single.log` run 2 (`IGNORED (IsPendingSeek) state=0 ...138998`, then `OnPipelineSeeked ...142067`).

Totals over the 10 seek-case logs: 15 handled-after, 44 ignored.

**6. What WMPI does in each phase.** The flag is `PipelineController::IsPendingSeek()`, which is `pending_seek_except_start_`. It is set in `PipelineController::Seek` (`pipeline_controller.cc:72`) and cleared just before `seeked_cb_` (`:345`).

- From `Seek()` until `OnPipelineSeeked`: every buffering state is dropped (`web_media_player_impl.cc:2299`).
- After `OnPipelineSeeked`, HAVE_NOTHING: readyState becomes 2 (`:2383`), and HTMLMediaElement, still seeking, calls `FinishSeek` (`html_media_element.cc:2327`). That queues `timeupdate` + `seeked`.
- After `OnPipelineSeeked`, HAVE_ENOUGH: readyState becomes 3 or 4, and `TimeChanged()` is called. If `seeked` was not sent yet, it is sent now; then `playing`.

**7. currentTime in each phase.**

- While seeking (WMPI `seeking_`): WMPI `seek_time_` (`web_media_player_impl.cc:1431`).
- After `OnPipelineSeeked`: if paused, `paused_time_` is captured once from the pipeline (`:1825`). If playing, it is `PipelineImpl::GetMediaTime`:
  - `seek_time_` is cleared in `OnSeekDone`.
  - The renderer is `MojoRenderer`, which uses an interpolator. `StartPlayingFrom` sets its bounds to (target, target) (`mojo_renderer.cc:163`). After that it follows `OnTimeUpdate` values, which `MojoRendererService::UpdateMediaTime` sends every 125 ms with `max_time` = time + 250 ms when rate > 0 (`mojo_renderer_service.cc:278`).
  - The value comes from `StarboardRenderer::GetMediaTime`, which returns `seek_time_` while `buffering_state_` is HAVE_NOTHING, and the SbPlayer time otherwise (`starboard_renderer.cc:591-593`).
  - `PipelineImpl` clamps so time never goes backwards (`pipeline_impl.cc:1552`).

Pre-seek window: `StarboardRenderer` hides the SbPlayer time only while HAVE_NOTHING. After a relabelled Presenting (issue 3) it returns the AVPlayer time even though that seek has not finished.
- On the simulator AVPlayer reports the target immediately, so no stale value appears.
- On the device, the YouTube log shows AVPlayer kept reporting 4122.13 s for about 800 ms during the seek (`GetMediaTime: sbplayer time=4122.13s` lines). If a relabelled HAVE_ENOUGH arrived in that window, the page would see the old position, and the clamp would hold it. That combination was not run: UNVERIFIED (issue 6).

Also verified: currentTime stays at the target for a while after `seeked` on every simulator seek. Two parts:
- Baseline of about 220-260 ms: the last `OnTimeUpdate` before playback is sent with rate 0, so `max_time` equals the target and the interpolator is capped there. The next update with rate > 0 comes about 260 ms later, because `UpdateMediaTime(force=false)` skips unchanged values (`mojo_renderer_service.cc:271-273`; `MojoRenderer::OnTimeUpdate` lines in `sim-single-v3.log`).
- Extra time while the StarboardRenderer thread is blocked in `SbPlayerGetInfo` (`SLOW total_us=580125 currentTime_us=580077`), so no `OnTimeUpdate` is sent (issue 4). Runs with blocks over 300 ms froze for 737-939 ms; runs without froze for 210-259 ms.

### B. The platform seek

**8. Why the platform seek is asynchronous, and which queue runs each step.**

| Step | Thread/queue | Evidence |
|---|---|---|
| `SbPlayerSeek` / `seekTo:ticket:` | StarboardRenderer thread (`main=0`); dispatch_async to the main queue (`application_player.mm:646`) | logs |
| `_ticket` assignment, Prerolling report, `seekToTime:` | main queue (`main=1`) | logs |
| AVPlayer completion handler | main, 107/107 | logs |
| completion of a superseded seek | main, synchronously inside the next `seekToTime:` call | `finished=0` logged before "seekToTime returned" |
| `setPlaybackRate` / `setVolume` / every `SbPlayerGetInfo` getter | StarboardRenderer thread | logs |

The SDK header `AVPlayer.h:351-353` says a prior seek's completion handler "will be invoked immediately with the finished parameter set to NO". It says nothing about which queue runs the handler, which is marked `NS_SWIFT_SENDABLE`, meaning any queue. Running on main is observed on the simulator, not promised by Apple.

The header also says KVO notifications are serialized on the main queue by default (`AVPlayer.h:49`). AVPlayerItem notifications may be posted on a different thread (`AVPlayerItem.h:23`).

**9. Seek tickets.**

- Bridge: `PrepareForSeek` `++ticket_` (`sbplayer_bridge.cc:496`); `Seek` `++ticket_` and passes it on (`:524-525`). A status is accepted if its ticket equals `ticket_` or is INITIAL (`:1232`).
- Wrapper: `_ticket` is assigned on main when the dispatched block runs (`application_player.mm:654`). Every status reads `self->_ticket` at send time (`:719`). The completion block captures neither the ticket nor `finished` (`:636-641`).

Yes, a status can carry the wrong ticket. The exact path:
1. Seek A is issued on main with `_ticket`=7.
2. Seek B's block sets `_ticket`=9 and calls `seekToTime:`.
3. AVPlayer calls A's handler synchronously with `finished=NO`.
4. The handler calls `updatePlayerState(Presenting)` with ticket 9, the bridge ACCEPTS it, and HAVE_ENOUGH goes out while B is still seeking.

Example: `sim-double.log` run 1: `completion finished=0 target_us=300000000 start_ticket=7 cur_ticket=9` → `ACCEPTED state=2 ticket=9` → `FinishSeek ready_state=3` → page `seeked` at +61 ms. B's real completion came 21 ms later (`finished=1 ... start_ticket=9`).

Counts (10 seek-case logs): 21/21 cancelled seeks were relabelled. 19 were accepted. 2 were dropped, only because the next seek's `PrepareForSeek` had already bumped the bridge ticket (`sim-triple.log`: `DROPPED state=2 ticket=25 cur=26`).

**10. Seek before Initialized, or while not ready.**
- Before Initialized: `seekTo` returns without assigning `_ticket` and never reports anything (`application_player.mm:649-653`). This matches the documented contract (`url_player.h:74-76`).
- Not ready to play after Initialized: `setCurrentMediaTime` returns with no status, after `_ticket` has already been changed (`:625-630`).

In both cases no completion is ever reported. Neither is reachable from Chromium: `StartPlayingFrom` → `Seek` only runs after `init_cb_`, which runs only on Initialized (`starboard_renderer.cc:1290-1298`). AVPlayer and item statuses do not go back from ReadyToPlay (Failed is reported as an error instead).

Confirmed by run (`sim-probe-preinit.log`): the page set `src` and `currentTime=200` in the same task. PipelineController held the seek until startup finished, and AVPlayer got it with `initialized=1`.

So not every seek gets exactly one completion. Superseded seeks get one completion each, carrying the wrong ticket, and the final seek gets two Presenting reports. A seek destroyed in flight gets none, which is safe (D16). The "before Initialized" case cannot happen from Chromium.

### C. Overlapping seeks

**11. What each layer does with overlapping seeks.** Runs: `sim-double.log`, `sim-triple.log`, `sim-double0.log` (3 runs each), plus `sim-double-nomainct.log`.

- Blink/WMPI: each `currentTime=` sets a new `seek_time_`.
- PipelineController queues a seek only while a pipeline seek is in progress (`pipeline_controller.cc:318`). A pipeline seek finishes in about 2-4 ms, so every seek is dispatched, even two in the same task (`double0`: `seekTo (main queue)` for both 300 and 100).
- `UrlPlayerDemuxer::CancelPendingSeek` is a no-op (`url_player_demuxer.cc:116`).
- StarboardRenderer and the bridge flush and seek each one.
- The platform gets every seek: double 10/10, triple 13/13 (including the start seeks).
- AVPlayer cancels the earlier seeks with `finished=0`, and the wrapper relabels each cancellation as Presenting for the newer seek (issue 3).
- Apple TV: not run (device out dir has an empty `args.gn`).

**12. `seeked` or playing before the platform reaches the final target.** Yes. Two causes:
- The flush HAVE_NOTHING (issue 1, readyState 2).
- The relabelled Presenting (issue 3, readyState 3 + `playing`).

Triple run 1 got 3 `seeked` events, one per seek, each sent before the platform finished it.

Stale currentTime after `seeked`: not on the simulator (0 CLAMPED, values equal the target). currentTime does freeze at the target: 210-259 ms baseline, up to 939 ms with the thread block (A7, issue 4). On device a stale pre-seek value is possible (issue 6), UNVERIFIED.

**13. Presenting reports per seek.**
- Single seek: exactly 1 (`sim-single.log`: 7 seeks, 7 accepted).
- Superseded seek: 1, carrying the newer ticket.
- Final seek of a burst: 2, the relabelled one plus its own. Each posts a HAVE_ENOUGH, and each calls `OnUrlPlayerPresenting`, which re-applies the rate (`sim-double.log` run 1: `ACCEPTED state=2 ticket=9` twice).

### D. Lifecycle, ordering and threads

**14. Can a buffering task from one seek arrive during the next?** Yes, at the platform level: issue 3 does exactly that, and the ticket check does not catch it because the ticket is wrong at the source.

Within Chromium, StarboardRenderer's posted `OnBufferingStateChange` tasks use `weak_factory_`, which is invalidated only in the destructor (`starboard_renderer.cc:231`). Nothing cancels them on Flush. A HAVE_ENOUGH posted just before a Flush would still be delivered; WMPI drops it only if it arrives before `OnPipelineSeeked`. Not observed: 172/172 posted tasks ran with the state still current (F). Theoretical only.

Chromium's renderers cancel this way: `VideoRendererImpl` invalidates `cancel_on_flush_weak_factory_` (`video_renderer_impl.cc:124`), and `RendererImpl`'s state machine drops buffering changes while not PLAYING.

**15. Rate, volume and pause during a seek.**
- `PrepareForSeek` → rate 0, and `CompleteSeek` → `SetPlaybackRate` (`pipeline_impl.cc:1082`) → rate 1 (bridge `seek_pending_` is already false). Both are applied directly to AVPlayer on the StarboardRenderer thread.
- The seek runs later on main. There is no ordering between them.
- `sim-double.log` run 1: `setPlaybackRate 1 ... mono_us=...120541 main=0` overlaps main's `setCurrentMediaTime ...120316` → `seekToTime returned ...121214`. Rate 1 was also set at `...118609`, while the seek to 300 was still in flight.
- Not safe by design. On the non-URL path the same calls are serialized on the player's job thread.
- Measured effect (F): AVPlayer's rate was 0 when all 15 measured `seekToTime:` calls were issued, so no seek started while playing from the old position. rate=1 does reach AVPlayer while the seek is still in flight. In the destroy probe, rate=1 was even applied after the page had started teardown.
- `setPaused` is never called by the Starboard path (no log hits).

**16. Destroy while a seek is in flight.** Code read, confirmed by run (`sim-probe-destroy.log`: seek to 100, then `removeAttribute(src)+load()` 5 ms later).
- Run: the in-flight seek's completion never ran (no `finished=0` or `finished=1`), and no status reached Chromium. `destroy` and `shutdownPlayer` ran on main after `~StarboardRenderer`. Teardown waited about 60 ms behind a blocked `SbPlayerGetInfo`.
- `destroyUrlPlayer` removes the player from `_urlPlayers` and disables callbacks under `@synchronized` (`player_manager.mm:64-76`), then dispatches `destroy` to main.
- A pending `seekTo` block still runs on main. `_player` is nil after `shutdownPlayer`, so the status check logs "not ready" and returns.
- A completion invoked by `replaceCurrentItemWithPlayerItem:nil` sees `_destroyCalled` and returns (`:703`).
- Callbacks are safely off. One leftover: any later Starboard call with that `SbPlayer` would take the non-URL branch and cast the Obj-C object to `SbPlayerPrivate`. Chromium does not do that after destroy (UNVERIFIED that nothing does).

**17. Fields written on one thread and read on another.**

| Field | Written | Read |
|---|---|---|
| `_ticket` | main (`seekTo`) | main/notification threads (`updatePlayerState`) |
| `_playerState`, `_errorOccurred`, `_frameWidth`, `_frameHeight` | `updatePlayerState`: main, or any thread for AVPlayerItem notifications | StarboardRenderer thread (`duration`, `frameWidth`, GetInfo) |
| `_totalFrames`, `_totalDroppedFrames` | main timer | StarboardRenderer thread |
| `_player` | main (`shutdownPlayer` sets nil) | StarboardRenderer thread (all getters/setters) |
| `_destroyCalled` | main | main and notification threads |
| `_insufficientExternalProtection` | KVO (main by default) | any thread (`hdcpState`) |

Established:
- Completion handlers ran on main in 107/107 cases (observed, not promised).
- `playbackStalled` and `playerItemDidReachEnd` ran on main in the stall and end-of-stream runs (2/2; F). Off-main delivery is allowed by the header but was not observed.
- KVO is on main (header).
- AVPlayerItem notifications may be on any thread (header).
- `UIApplication` notifications are on main.

Assumed: that `-[AVPlayer setRate:]` and the getters may be called from a background thread. The header allows this for tvOS 16+, and the deployment target is 17+ (`build/config/ios/ios_sdk_overrides.gni:15`). There is no lock around any of these fields except `_callbacksEnabled`.

**18. Thread blocked during a seek.**
- YouTube log: thread 10441177 (StarboardRenderer) is silent from `.776769` (`SbPlayerBridge::Seek`) to `.816320` (first `GetMediaTime`). That is 40 ms, and the Prerolling status posted at `.776919` waits behind it.
- Code: `MojoRendererService::StartPlayingFrom` → `UpdateMediaTime(force)` → `StarboardRenderer::GetMediaTime` → `SbPlayerGetInfo` → `applicationPlayer.currentMediaTime` → `AVPlayer.currentTime`.
- Measured on the simulator with production-only reads on main:
  - `currentTime` takes 27-38 ms and `currentItem.currentDate` takes 15-35 ms right after every seek.
  - `currentTime` takes 400-600 ms once rate=1 is set during or right after a seek. It often returns within microseconds of the seek's completion (`SLOW ... mono_us=...997865` vs `completion ... 997853`).
  - How long the block lasts follows AVPlayer's own seek latency. In a later session (`v3`, `v4` logs) seeks were 5x faster, and the blocks were 47-72 ms with none over 300 ms. The per-seek block was always present.

### E. Compare

**19. Non-URL path.**
- `SbPlayerPrivateImpl::Seek` sets `media_time_` to the target synchronously under a mutex (`player_internal.cc:74`), so GetInfo never shows the pre-seek time.
- Seek, rate and volume all run as jobs on one PlayerWorker thread, and the ticket is stamped on that thread when the seek job runs (`player_worker.cc:162-188`).
- A prior seek cannot report Presenting with a newer ticket, because the handler resets the renderers in `Seek` and `OnPrerolled` runs on the same thread.
- `GetInfo` reads cached values and does not block.

So issues 3, 4, 5, 6, 7, 10 and 11 are URL-player specific. Issues 1, 2, 8 and 14 are in `StarboardRenderer`, shared by all Starboard playback. Issue 1 applies to non-URL playback by code read (same Flush and same WMPI path); not run.

**20. Where Cobalt departs from Chromium's assumptions, and what is visible.**

| Chromium assumes the renderer... | Cobalt | Visible? |
|---|---|---|
| does not report HAVE_NOTHING to the pipeline on Flush (absorbed in `RendererImpl`) | reports it | Yes: early `seeked` (issue 1) |
| reports HAVE_ENOUGH only when data at the new position is ready | reports it on a relabelled cancelled seek | Yes: early `seeked`/`playing` (issue 3) |
| has a cheap `GetMediaTime` that never blocks the renderer sequence | blocks 47-72 ms after every seek, up to 600 ms when AVPlayer is slow | Yes: currentTime frozen after `seeked`, teardown delayed (issue 4) |
| applies rate and seek in call order | does not | Ordering verified; play-from-old-position not observed (issue 5) |
| reports underflow when it runs out of data | ignores Prerolling | Yes: no `waiting`, readyState stays 3, currentTime frozen during a stall (issue 9) |
| cancels stale work on Flush | does not | No (not observed) |

## 3. Fix direction for each VERIFIED issue (not implemented)

1. **Issue 1:** don't send HAVE_NOTHING from `Flush`; just set `buffering_state_`. Or deliver it before `flush_cb` so it is ordered before the ack. This matches `RendererImpl`, which never reports HAVE_NOTHING to the pipeline on flush.
2. **Issue 2:** goes away with issue 1. Don't make WMPI depend on cross-thread order.
3. **Issue 3:** capture the ticket in the seek block and report Presenting only when `finished == YES` and the captured ticket is still current. Alternatively, report every status with the captured ticket and let the bridge drop it. This matches how the non-URL PlayerWorker stamps tickets on the thread that owns the seek.
4. **Issue 4:** don't call AVPlayer getters on the StarboardRenderer thread. Keep a cached time from `addPeriodicTimeObserverForInterval:` (main queue) plus the seek target, and have GetInfo read the cache, the way `SbPlayerPrivateImpl` caches `media_time_`.
5. **Issue 5:** run rate, volume and pause on the same serial (main) queue as the seek, in call order. This matches PlayerWorker serializing everything on its job thread.
6. **Issue 7 (low):** if a seek ever must be dropped, still report something for its ticket, or keep the documented "hold until Initialized" contract and DCHECK it in the bridge.
7. **Issue 9:** map a sustained stall to BUFFERING_HAVE_NOTHING and recovery to HAVE_ENOUGH, the way `RendererImpl` reports underflow.
8. **Issue 10:** hop AVPlayerItem notifications to main before touching state, as the KVO paths already do (`application_player.mm:400, 420`).
9. **Issue 11:** use `CMTimeConvertScale(t, 1000000, ...)` or double math.

## 4. Experiments and logs

Build: `ninja -C out/tvos-arm64-simulator_qa cobalt -j14`. The first build was by you, after `cobalt/internal` failed to compile; the later builds were incremental rebuilds by me after each log change (v2: no `currentTime` on main; v3: section F logs; v4: v3 minus the rate-at-issue reads). The bundle id is `dev.cobalt.tvos`.

Install: `xcrun simctl install 011B3A91-D628-43E8-969E-671832900A4B out/tvos-arm64-simulator_qa/cobalt.app`. Each run: `run_sim.sh <name> "<query>"`, which launches with `--console-pty --terminate-running-process` and stops at `Summary:`. The stream is `src=http://127.0.0.1:8080/streams/x36xhzz/x36xhzz.m3u8` in all runs.

| Log | Query | Page result | What it shows |
|---|---|---|---|
| `runs/sim-single.log` | `case=single&runs=3` | FAIL 3 | Both HAVE_NOTHING orders; early `seeked` at readyState 2; GetInfo blocks |
| `runs/sim-double.log` | `case=double&runs=3` | PASS 1 / FAIL 2 | Relabelled `finished=0` (3/3) |
| `runs/sim-triple.log` | `case=triple&runs=3` | FAIL 3 | 6 relabels, 2 dropped, 3 `seeked` in one run |
| `runs/sim-double0.log` | `case=double0&runs=3` | PASS 1 / FAIL 2 | Same-task seeks both reach AVPlayer |
| `runs/sim-single-nomainct.log` | `case=single&runs=3` | PASS 1 / FAIL 2 | After removing main-thread `currentTime` from my logs: main not blocked, background still blocked |
| `runs/sim-double-nomainct.log` | `case=double&runs=3` | FAIL 3 | Same, double |
| `runs/sim-single-v3.log`, `runs/sim-double-v3.log` | `case=single&runs=2`, `case=double&runs=3` | PASS 5 | Rate at issue 0; mono time path; no long blocks |
| `runs/sim-single-v4.log`, `runs/sim-double-v4.log` | `case=single&runs=3`, `case=double&runs=3` | PASS 6 | Same without the main-thread rate reads: still no long blocks, per-seek 47-72 ms block remains |
| `runs/sim-probe-preinit.log`, `runs/sim-probe-destroy.log` | `probe.html?case=preinit` / `destroy` | n/a | B10, D16 |
| `runs/sim-stall-proxy4.log` | `src=` via `stall_proxy2.py 4 60`, `start=1&watch=80` | n/a | Issue 9 stall |
| `runs/sim-watch-end2.log` | `start=625&watch=20` | n/a | EndOfStream path, notification thread |
| `runs/sim-watch-stall.log`, `sim-watch-end.log`, `sim-stall-proxy{,2,3}.log` | watch / proxy attempts | n/a | Did not produce a stall or end; kept for the record (see F) |
| (discarded) | `case=single&runs=3` | PASS 3 | Old 16:28 binary under the wrong bundle id |

Tallies: `grep -c` over those logs for `HANDLED state=0`, `IGNORED (IsPendingSeek) state=0`, `completion finished=0`, `ACCEPTED state=2`, `DROPPED`, `CLAMPED`.

Logs added (`[ABHIJEET][SEEK]`, with `mono_us`). Everything is in `seek-tracing-logs.patch`:

| File | Functions |
|---|---|
| `starboard/tvos/shared/media/application_player.mm` | `playbackStalled`, `playerItemDidReachEnd`, `setPaused`, `setPlaybackRate`, `setVolume`, `setCurrentMediaTime` (before and after `seekToTime:`, plus the completion with finished/start ticket/current ticket/thread), `seekTo:ticket:` (caller and main queue), `updatePlayerState`, `destroy` |
| `starboard/tvos/shared/media/player_get_info.mm` | `SbPlayerGetInfo`: per-getter timing, logged when over 3 ms |
| `media/starboard/sbplayer_bridge.cc` | `PrepareForSeek`, `Seek`, `SetPlaybackRate`, `OnPlayerStatus` (ACCEPTED/DROPPED) |
| `media/starboard/starboard_renderer.cc` | `Flush`, `StartPlayingFrom`, `GetMediaTime`, `OnPlayerStatus` (Presenting), `OnBufferingStateChange` |
| `media/mojo/clients/mojo_renderer.cc` | `OnFlushed`, `OnBufferingStateChange` |
| `media/base/pipeline_impl.cc` | `RendererWrapper::CompleteSeek`, `RendererWrapper::OnBufferingStateChange`, `OnBufferingStateChange`, `OnSeekDone`, `GetMediaTime` (clamp only) |
| `media/filters/pipeline_controller.cc` | `Seek`, `Dispatch` (seek and `seeked_cb`) |
| `third_party/blink/renderer/platform/media/web_media_player_impl.cc` | `Seek`, `OnPipelineSeeked`, `OnBufferingStateChangeInternal` (IGNORED/HANDLED) |
| `third_party/blink/renderer/core/html/media/html_media_element.cc` | `FinishSeek` |

Not done:
- Apple TV runs: `out/tvos-arm64-device_qa/args.gn` is empty; it needs a device config before `cobalt` can be built.
- nplb.
- A non-URL (progressive) comparison run.

## F. Follow-up runs (added logs to confirm open items)

New logs (all `[ABHIJEET][SEEK]`, included in `seek-tracing-logs.patch`):

| File | Function | Purpose |
|---|---|---|
| `starboard_renderer.cc` | `Flush` | LOG(ERROR) in the null-`player_bridge_` branch |
| `starboard_renderer.cc` | `OnPlayerStatus` | Prerolling ignored, EndOfStream |
| `mojo_renderer.cc` | `OnTimeUpdate` | time and max_time |
| `application_player.mm` | `shutdownPlayer` | before and after `replaceCurrentItemWithPlayerItem:nil` |
| `application_player.mm` | `setCurrentMediaTime` | rate and timeControlStatus at issue (added for v3, removed again for v4) |

Helpers, saved in `probe/`:
- `probe.html`, served on 127.0.0.1:8090 from the scratchpad.
- `stall_proxy2.py` on 127.0.0.1:8091: serves the first N segments at full speed, then delays every later segment.

| Item | Run (log) | Result | Status |
|---|---|---|---|
| B10 seek before init reaching the platform | `probe.html?case=preinit` (`sim-probe-preinit.log`) | The page set `src` and `currentTime=200` in the same task. PipelineController held the seek until startup's `OnSeekDone`. AVPlayer got `seekTo 200` with `initialized=1`, ticket 5. The startup Presenting(3) was correctly DROPPED (cur=4). | Unreachable from Chromium: VERIFIED |
| D16 destroy while a seek is in flight | `probe.html?case=destroy` (`sim-probe-destroy.log`) | Seek to 100, then `removeAttribute(src)+load()` 5 ms later. `~StarboardRenderer` → `destroy` and `shutdownPlayer` on main. The in-flight seek's completion never ran, not even `finished=0`, and no status reached Chromium. `~StarboardRenderer` waited about 60 ms behind a blocked `SbPlayerGetInfo` (`SLOW total_us=60521`). rate=1 was still applied to AVPlayer after the page had started teardown. | Safe: VERIFIED |
| Issue 9 stall handling | `stall_proxy2.py 4 60`, `start=1&watch=80` (`sim-stall-proxy4.log`) | At 40.15 s: `playbackStalled -> Prerolling ticket=5 main=1`, then `StarboardRenderer::OnPlayerStatus Prerolling ignored, buffering_state_=1`. No HAVE_NOTHING, no `waiting`, readyState stayed 3, and currentTime froze at 40.15 for the rest of the watch. | VERIFIED |
| Issue 10 notification thread | stall run + `start=625&watch=20` (`sim-watch-end2.log`) | `playbackStalled` and `playerItemDidReachEnd` both arrived on main (`main=1`). EndOfStream reached `client_->OnEnded()`. | On main in 2/2; header still allows off-main |
| Issue 5 visible effect | `sim-single-v3.log`, `sim-double-v3.log` | `avplayer_rate_at_issue=0 timeControlStatus_at_issue=0` for all 15 `seekToTime:` issues: `PrepareForSeek` pauses AVPlayer first, so no seek started while playing from the old position. rate=1 still arrives during the seek (before completion). | Ordering bug real; play-from-old-position not observed |
| Issue 4 freeze attribution | all runs | blocks over 300 ms present: frozen 737-939 ms (6 logs, 18 runs). Absent: frozen 210-259 ms (`v3`, `v4`, 11 runs). | VERIFIED correlation |

More on the issue 4 freeze:
- The baseline of about 220-260 ms comes from the mojo time path (`sim-single-v3.log`). The last `OnTimeUpdate` before playback carries `max_time == target` because the rate was 0. The next one with rate > 0 arrives about 260 ms later, since `UpdateMediaTime(force=false)` skips unchanged values (`mojo_renderer_service.cc:271-273`).
- The block length depends on AVPlayer's own seek latency, not Cobalt code. Seeks to 500 s took 618-786 ms in the earlier session and 113-138 ms later (`since_issue_us`). The long blocks disappeared with them, even after I removed the v3 main-thread reads (`v4`).
- The 47-72 ms block after every seek is still present in `v4`.

| Item | Result | Status |
|---|---|---|
| D14 stale posted buffering task | 172/172 posted `OnBufferingStateChange` tasks ran with the state still current. | Not observed (theoretical only) |
| Issue 8 null-bridge Flush | 0 hits in 19 runs. | Not observed |
| Issue 6 stale pre-seek position on device | Needs Apple TV. The device build failed at once: `ninja: error: unknown target 'cobalt'`, because `out/tvos-arm64-device_qa/args.gn` is empty. Not changed without your OK. | UNVERIFIED (pending device) |

Correction: the prompt's "missing segments 390-400 s" did not produce a stall on the simulator. The local playlist is 634.6 s and 64 segments, and playback ran through 383-413 s (`sim-watch-stall.log`).

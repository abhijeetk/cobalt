# Issue 1 on the non-URL path: MSE seek page

- Date: 2026-12-10.
- Spec: `ISSUE-1-FLUSH-PLAN.md` sections 1.2, 3, 7.2 and 7.4 (the "tvOS non-URL (MSE)" gate).
- Branch `wip/issue-1-starboard-renderer-flush-no-have-nothing`, HEAD `b448c4ea45fe7`, with the
  uncommitted `[ABHIJEET][SEEK]` tracing (10 files) in every build. Nothing was committed, pushed,
  stashed, reset or checked out.
- Scratch: `/private/tmp/claude-501/s/861199886679/scratchpad/mse/` (build logs, raw run logs,
  `fix-sr.patch`, `tracing-sr-{before,after}.patch`, the first debug runs in `dbg/`).

## 1. Files

| File | What |
|---|---|
| `/Users/abhijeet/Desktop/upstream-v1/test-pages/hls-urlplayer/mse-seek-test.html` | New page. One case per launch: `?case=NAME`, optional `&runs=N` and `&media=DIR` |
| `/Users/abhijeet/Desktop/upstream-v1/test-pages/hls-urlplayer/mse/media/` | New media: `manifest.json`, `video/init.mp4`, `video/seg-000..023.m4s`, `audio/init.mp4`, `audio/seg-000..023.m4s` (23 MB) |
| `seek-investigation-20261209/mse/make_media.py` | Remuxer that made the media (TS to fragmented MP4, no re-encode) |
| `seek-investigation-20261209/mse/mse_sim.sh` | Simulator wrapper, adapted from `seekend/measure_end.sh`. `mse_sim.sh <tag> [cases]`, env `RUNS` (launches per case, default 3), `PAGE_RUNS` (adds `&runs=N`), `SKIP_INSTALL=1` |
| `seek-investigation-20261209/mse/mse_dev.sh` | Apple TV wrapper, adapted from `seekend/measure_end_dev.sh`. Same env, plus `manual` mode. Starts a server on `192.168.1.6:18080` only if none serves the test root, and stops only that one |
| `seek-investigation-20261209/mse/analyze_mse.py` | Analyzer, adapted from `seekend/analyze_end.py`. `analyze_mse.py <runs dir> <tag> [cases]`, or `--log <file>` for one log (for example a manual session) |
| `seek-investigation-20261209/runs/mse-{sim,sim-base,sim-x4,sim-base-x4}-<case>-<n>.log` | Run logs |

No existing page, script or sample was edited. The original TS segments were only read (sha1 of
`url_846/...ts` unchanged: `8c6adb6e...`).

## 2. Media

### 2.1 What was available

- Under the test root there is only the HLS stream `streams/x36xhzz` (MPEG-2 TS, 64 segments of
  10 s, H.264 High 3.1 848x480 60 fps with B-frames, AAC-LC 44.1 kHz stereo, ADTS). No MP4 or WebM.
- MSE cannot take the TS as is: `media_buildflags.h` in the simulator build has
  `ENABLE_MSE_MPEG2TS_STREAM_PARSER() (0)`, and the page logs
  `isTypeSupported(video/mp2t; codecs="avc1.64001f,mp4a.40.2")=false`.
- Tools: `which ffmpeg ffprobe MP4Box mp4fragment` finds none. `/Users/abhijeet/Documents/ffmpeg`
  exists (x86_64, `com.apple.quarantine` set) but is killed at start (rc 137), so it was not used.
  Nothing was installed and no quarantine flag was changed.
- So the media was made with a small Python remuxer (`python3` is installed). It copies the H.264
  and AAC samples from the TS into fragmented MP4. Same content as the URL-player tests.

### 2.2 How it was made (exact command)

```
cd /Users/abhijeet/code/cobalt-github/src/seek-investigation-20261209/mse
python3 make_media.py \
  /Users/abhijeet/Desktop/upstream-v1/test-pages/hls-urlplayer/streams/x36xhzz/url_6/193039199_mp4_h264_aac_hq_7.m3u8 \
  /Users/abhijeet/Desktop/upstream-v1/test-pages/hls-urlplayer/mse/media 24
# wrote 24 segments, avc1.64001f mp4a.40.2 848x480, 44100 Hz 2 ch, duration 240.000 s
```

- First 24 TS segments, so 240 s (4 min), clear (no DRM).
- Separate tracks: one video and one audio SourceBuffer. One TS segment gives one `moof`+`mdat`
  per track, 10 s each. Each video segment starts with an IDR frame (the script checks it); IDR
  frames at samples 0 and 267 of a segment (about 4.45 s GOP).
- Video: timescale 90000, `trun` version 1 with signed composition offsets (B-frames), rebased so
  the first video PTS is 0. Audio: timescale 44100, 1024-sample frames, contiguous across segments;
  the one AAC frame before the first video PTS is dropped.
- Sanity check outside Cobalt: `avconvert --preset PresetPassthrough` read
  `init.mp4 + seg-000 + seg-001` of each track without error.

### 2.3 MIME types and evidence

| MIME | Page (`isTypeSupported` / `canPlayType`) | Code |
|---|---|---|
| `video/mp4; codecs="avc1.64001f"` | true / "probably" | Non-HLS MIME goes to `starboard::CanPlayMimeAndKeySystem` (`starboard/tvos/shared/media_can_play_mime_and_key_system.mm:113`, `starboard/shared/starboard/media/mime_util.cc:186`), then `MediaIsVideoSupported`: H.264 is supported when SDR and within 1080p (`starboard/tvos/shared/media_is_video_supported.mm:72-73`) |
| `audio/mp4; codecs="mp4a.40.2"` | true / "probably" | `MediaIsAudioSupported`: AAC, AC-3, E-AC-3 and Opus (`starboard/tvos/shared/media_is_audio_supported.mm:25-29`) |
| `video/webm; codecs="vp9"` | false | VP9 needs HW VP9 or the SW builder (not checked further) |
| `audio/webm; codecs="opus"` | true | as above |
| `video/mp2t; ...` | false | build flag off, see 2.1 |

Blink log lines confirm the same: `media_source.cc:571] isTypeSupported("video/mp4; codecs=\"avc1.64001f\"") -> true`
and `addSourceBuffer("video/mp4; codecs=\"avc1.64001f\"")` / `("audio/mp4; codecs=\"mp4a.40.2\"")`.

## 3. The page

`mse-seek-test.html`: `fetch` + `appendBuffer` into two SourceBuffers, appends serialized on one
promise chain. It logs `sourceopen`/`sourceended`/`sourceclose`, every append with the buffered
ranges (element, video and audio), and every media event with readyState (`loadstart`,
`loadedmetadata`, `loadeddata`, `durationchange`, `seeking`, `seeked`, `ended`, `play`, `pause`,
`playing`, `waiting`, `stalled`, `canplay`, `canplaythrough`, `emptied`, `error`). Conventions as
`seek-end-test.html`: `TL +Nms event ...` lines with currentTime/readyState/seeking/ended/paused,
`TL +Nms JS sets currentTime = X (seek n=K ... inbuf=... buffered=...)`, a `SEEK n=K done` line
per seek (latency, readyState at `seeked`, `waiting` count), one `RESULT case=... PASS|FAIL` and
`Summary:`. Console prefix `[MseSeekTest]`. A `seeked` with readyState < 3 is an early seeked.

| Case | Setup | Seeks | PASS |
|---|---|---|---|
| `inbuf` | 0-60 s appended, playing, at about 6 s | +2, -3, +5, +2, -3 s from the playhead, each after the previous `seeked` + 1.5 s | every `seeked` with readyState >= 3 within 10 s |
| `outbuf` | 0-40 s appended, playing | 150 then 90 s (runs 2, 3 of `&runs`: 210/65, 120/45); the `seeking` handler appends the target segments | `seeked` with readyState >= 3 at the target; targets checked to be unbuffered |
| `rapid` | as `inbuf` | base +2, -3, +5, +1, +4 s, 20 ms apart, no wait | no `seeked` below readyState 3, ends within 3 s of the last target |
| `paused` | as `inbuf`, then `pause()`, 1 s | +3, -4 s | every `seeked` with readyState >= 3 |
| `end` | 0-20 s and 220-240 s appended, `endOfStream()`, playing | `duration - 0.5` (playing), then `duration` (ended, paused) | each seek leaves `seeking` (`seeked` or `ended`) within 10 s |
| `manual` | pump keeps -10 s..+30 s around the playhead appended, removes data older than 90 s, calls `endOfStream()` when the last segment is in | remote keys, see section 6 | none, no `Summary` |

`&runs=N` repeats the seek series N times in one launch (`inbuf`, `paused`, `rapid`, `outbuf`,
`end`).

## 4. Path confirmation

Every one of the 36 simulator logs (fix and base) has exactly one
`player_create.cc(92)] SbPlayerCreate() called with audio mime "audio/mp4; codecs="mp4a.40.2"", video mime "video/mp4; codecs="avc1.64001f""`
and no `CreateUrlPlayer` and no `application_player.mm` line (analyzer `path=NON-URL`, 36 of 36).
`CreateUrlPlayer passed url` is logged at `media/starboard/sbplayer_bridge.cc:756` and
`SbPlayerCreate() called with` at `starboard/shared/starboard/player/player_create.cc:92`.
Every log also has as many `WMPI::Seek` lines as page seeks (no analyzer warning).

`ChunkDemuxer::Seek` completes at once for buffered targets (`media/filters/chunk_demuxer.cc:600-608`),
and the timings agree: `StarboardRenderer::StartPlayingFrom -> bridge Seek` comes 0.4 to 7.2 ms
after `WMPI::Seek` for in-buffer seeks (most under 2 ms; one seek 14.8 ms), against 13 to 19 ms for the `outbuf`
seeks, which wait for the append.

## 5. Results (simulator)

Fix = HEAD plus tracing. Base = the same with `git show HEAD -- media/starboard/starboard_renderer.cc`
reverse-applied (the flush `PostTask` of HAVE_NOTHING back). "x4" = `&runs=4` (4 series per
launch), added after the 3-launch base runs showed only one early seeked, to get more seeks.
Each row is 3 launches. rs = readyState. Latency = page ms from setting `currentTime` to `seeked`.
"Before Pres" = `FinishSeek` logged before `Presenting -> post HAVE_ENOUGH` for that seek (or no
Presenting before the next seek).

| Case | Build | PASS | Seeks | Early `seeked` (rs 2) | rs at `seeked` | Latency ms min / median / max | `waiting` per seek | posted state=0 | HANDLED state=0 | IGNORED state=0 | `seeked` before Pres |
|---|---|---|---|---|---|---|---|---|---|---|---|
| inbuf | fix | 3/3 | 15 | 0 | 4 x15 | 759 / 1236 / 2085 | 1 x15 | 0 | 0 | 0 | 0 |
| inbuf | base | 2/3 | 15 | 1 | 4 x14, 2 x1 | 2 / 1238 / 2069 | 1 x14, 2 x1 | 15 | 1 | 14 | 1 |
| inbuf x4 | fix | 3/3 | 60 | 0 | 4 x60 | 433 / 1419 / 2271 | 1 x60 | 0 | 0 | 0 | 0 |
| inbuf x4 | base | 0/3 | 60 | 4 | 4 x56, 2 x4 | 2 / 1249 / 2714 | 1 x56, 2 x4 | 57 | 4 | 53 | 4 |
| paused | fix | 3/3 | 6 | 0 | 4 x6 | 279 / 1503 / 1511 | 0 x6 | 0 | 0 | 0 | 0 |
| paused | base | 3/3 | 6 | 0 | 4 x6 | 278 / 1500 / 1520 | 0 x6 | 6 | 0 | 6 | 0 |
| paused x4 | fix | 3/3 | 24 | 0 | 4 x24 | 277 / 1501 / 1759 | 0 x24 | 0 | 0 | 0 | 0 |
| paused x4 | base | 0/3 | 24 | 6 | 4 x18, 2 x6 | 2 / 649 / 1757 | 0 x24 | 24 | 6 | 18 | 6 |
| rapid | fix | 3/3 | 15 (3 `seeked`) | 0 | 4 x3 | 97 / 103 / 105 | 0 x3 | 0 | 0 | 0 | 0 |
| rapid | base | 3/3 | 15 (3 `seeked`) | 0 | 4 x3 | 98 / 98 / 104 | 0 x3 | 3 | 0 | 3 | 0 |
| outbuf | fix | 3/3 | 6 | 0 | 4 x6 | 146 / 161 / 164 | 1 x6 | 0 | 0 | 0 | 0 |
| end | fix | 3/3 | 6 | 0 | 4 x6 | 15 / 944 / 962 | 1 x3, 0 x3 | 0 | 0 | 0 | 0 |

Totals, in-buffer seeks that can post the flush HAVE_NOTHING (inbuf, paused, first seek of each
rapid burst):

- Base: 105 posted, 11 HANDLED, 94 IGNORED. 11 early `seeked`, all at readyState 2, 2 to 7 ms
  after the seek, each matching one `HANDLED state=0` followed by `FinishSeek -> queue seeked
  ready_state=2` (pairing per seek window in the analyzer). Early seeks had 2 `waiting` while
  playing (one from `DoSeek`, one from the HAVE_NOTHING), as on the URL path (spec 1.2).
- Fix: 0 posted, 0 HANDLED, 0 IGNORED, 0 early `seeked`, 0 `FinishSeek ready_state=2`. Over all fix runs (all cases), 120 of 120
  `seeked` at readyState 4, and every `FinishSeek` is 0.2 to 8.4 ms after `Presenting -> post
  HAVE_ENOUGH` for the same seek.

So the page reproduces issue 1 on the non-URL path, and the fix removes it there. The base rate is
lower than on the URL path (spec 1.2: 21 of 54 handled on the simulator; here 11 of 105).

### 5.1 Why the base rate is low here

Per-seek tracing timeline (`mono_us` from `WMPI::Seek`, ms), base `inbuf`:

```
ignored  (runs/mse-sim-base-inbuf-2.log seek 2): flush=0.66 posted0=0.82 flushAck=0.83 mojoHN=0.90 mainHN=1.00 wrapDone=1.02 IGNORED=1.06 seekDone=1.10
handled  (runs/mse-sim-base-inbuf-1.log seek 5): flush=1.51 flushAck=1.74 posted0=1.80 wrapDone=1.83 mojoHN=1.89 seekDone=1.90 seekedCb=1.93 mainHN=2.04 HANDLED=2.08
```

(`posted0` = `StarboardRenderer::OnBufferingStateChange (posted task runs) state=0`, `flushAck` =
`MojoRenderer::OnFlushed`, `wrapDone` = `RendererWrapper::CompleteSeek posted OnSeekDone`,
`seekDone` = `PipelineImpl::OnSeekDone (main)`, `mainHN` = `PipelineImpl::OnBufferingStateChange
(main) state=0`.) Because `ChunkDemuxer::Seek` completes at once, the whole pipeline seek finishes
on main about 1 to 2 ms after `WMPI::Seek`. The HAVE_NOTHING usually gets to main first and is
dropped by `IsPendingSeek()`. It wins only when the posted task runs after the flush ack, here
60 us later, and then reaches main after `OnSeekDone`. On the URL path the gap is the same kind of
race, but the margins differ. Inference from these timelines, not measured on a larger set.

The early `seeked` then comes 2 to 7 ms after the seek, while Presenting comes 200 to 1,130 ms
later (paused x4: 202.7, 273.5, 408.0, 523.9, 524.0, 525.4 ms; inbuf base: 1,133 and 1,574 ms;
three inbuf x4 seeks got no Presenting before the next seek 1.5 s later).

### 5.2 Other observations (not from the fix)

- `rapid`: only the first seek of a burst posts the HAVE_NOTHING; seeks 2 to 5 run `Flush` with
  `buffering_state=0` (already HAVE_NOTHING), so nothing is posted (spec section 3). One `seeked`
  per burst, at readyState 4, in fix and base alike.
- `end`: the seek to `duration - 0.5` ends with `seeked` at rs 4, then `pause` and `ended` when
  playback reaches 240 s. The seek to `duration` while ended and paused gets `seeked` at rs 4 in
  15 to 37 ms, but `ended` stays false and no `ended` event fires (all 3 fix runs, and the debug
  run). Not looked into, and no base run of `end` (not asked). Whether this is pre-existing is
  UNVERIFIED.
- Seek latency inside the buffer is 0.3 to 2.7 s on the simulator, because SbPlayer prerolls from
  the previous keyframe (GOP about 4.45 s at 60 fps). Out-of-buffer seeks to a segment start
  (keyframe) take about 150 ms.

## 6. Manual mode

Key codes, from `content/browser/renderer_host/render_widget_host_view_tvos_uiview.mm`:
`remoteButtonFromPressType` (`:76-97`) maps the UIPress types, and `sendKeyEventWithRemoteButton`
(`:514-565`) sets `windows_key_code`. Arrows auto-repeat while held (`RemoteButtonSupportsAutoRepeat`,
`:109-118`).

| Remote | key / keyCode Cobalt sends | Page action |
|---|---|---|
| Left | `ArrowLeft` / 37 | seek -5 s |
| Right | `ArrowRight` / 39 | seek +5 s |
| Up | `ArrowUp` / 38 | seek +30 s |
| Down | `ArrowDown` / 40 | seek -30 s |
| Select (click) | `Enter` / 13 | play / pause |
| Play/Pause | `MediaPlayPause` / 179 | play / pause |
| Menu / Back | `Escape` / 27 | none (also goes to the system, `:392-395`) |

Every `keydown` and `keyup` is logged with `key`, `keyCode`, `code` and `repeat`, so other keys
can be mapped. Auto-repeat keydowns are logged and ignored (one seek per press). Targets are
clamped to `[0, duration - 0.1]`. Each seek is logged as in the automated cases (`JS sets
currentTime`, `TL` events, `SEEK n=K done ... rsAtSeeked=... EARLY_SEEKED`). The overlay
(34 px, top left) shows currentTime/duration, readyState, seeking, paused, ended, buffered ranges,
the last seek (from, to, latency, readyState at `seeked`, `waiting`), the seek count and the early
`seeked` count.

Launch on the Apple TV (the fix build is already installed, so `SKIP_INSTALL=1`):

```
cd /Users/abhijeet/code/cobalt-github/src
SKIP_INSTALL=1 seek-investigation-20261209/mse/mse_dev.sh device manual
# log: seek-investigation-20261209/runs/mse-device-manual-<HHMMSS>.log; Ctrl-C ends the session
python3 seek-investigation-20261209/mse/analyze_mse.py --log seek-investigation-20261209/runs/mse-device-manual-<HHMMSS>.log
```

The script starts `python3 -m http.server 18080 --bind 192.168.1.6` in the test root if nothing
serves it there. The page URL is `http://192.168.1.6:18080/mse-seek-test.html?case=manual`; the
raw launch it runs is:

```
xcrun devicectl device process launch --device 98468415-691B-5FA2-8721-5AC9FCC31658 --console \
  --terminate-existing abhijeet.tvos.org.chromium.chrome.unittests.dev \
  "http://192.168.1.6:18080/mse-seek-test.html?case=manual"
```

`--terminate-existing` ends a running Cobalt (for example the current YouTube session) first.
Automated device runs: `SKIP_INSTALL=1 seek-investigation-20261209/mse/mse_dev.sh device`
(all 5 cases, 3 launches each), then `analyze_mse.py seek-investigation-20261209/runs device`.

## 7. Build and restore

| Step | Result |
|---|---|
| Fix build at start | `ninja -C out/tvos-arm64-simulator_qa -n cobalt`: "no work to do" (`cobalt` dated Dec 10 20:13:56) |
| Base | `git apply -R` of `fix-sr.patch` (= `git show HEAD -- media/starboard/starboard_renderer.cc`), applied cleanly; `ninja ... cobalt -j14` rc 0, rebuilt `starboard_renderer.o` (`build-sim-base.log`); the diff showed the `PostTask` back |
| Restore | `git apply fix-sr.patch`; `git diff HEAD --stat`: `10 files changed, 449 insertions(+), 1 deletion(-)`, the same 10 files; `cmp tracing-sr-before.patch tracing-sr-after.patch`: identical |
| Rebuild | `ninja ... cobalt -j14` rc 0, then `ninja -n`: "no work to do" (`build-sim-restore.log`); installed for the `sim-x4` runs (`cobalt` dated Dec 10 22:59:47) |

## 8. Cleanup

- Simulator `011B3A91-...` shut down. It has the restored fix build installed as
  `dev.cobalt.tvos`. Only `cobalt.app` was installed; `nplb.app`
  (`org.chromium.ost.chrome.unittests.dev`) was not touched.
- Servers: the existing `127.0.0.1:8080` (serves the test root) was used and left running; `:8090`
  was not used. Nothing was started on `192.168.1.6:18080`.
- Nothing was launched on the Apple TV.
- `git status`: the same 10 modified tracked files as at the start.

## 9. UNVERIFIED

- Apple TV runs (automated and manual): not run, by request; `mse_dev.sh` is untested on the device.
  Its device id, bundle id and IP are copied from `seekend/measure_end_dev.sh`.
- The base early-`seeked` rate on the device. The race margin is about 0.1 ms on the simulator, so
  the device rate may differ either way.
- The `end` case on the base, and whether `ended` staying false after a seek to `duration` while
  paused is pre-existing (section 5.2).
- The remote key codes are from code; no keydown from a real remote has been logged yet. The
  manual mode logs them for checking.
- Other content (VP9, WebM, Opus, DRM, other GOP lengths) and other non-URL ports (Android TV,
  Linux).
- The remuxed media plays and seeks in Cobalt in all runs, but it was not checked with a
  conformance tool (no `ffprobe`/`MP4Box` on this machine).

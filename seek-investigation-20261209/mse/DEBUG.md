# Debugging seeks with the MSE page on the Apple TV

The page is `mse-seek-test.html` in the test server root
(`/Users/abhijeet/Desktop/upstream-v1/test-pages/hls-urlplayer`). It plays our
sample video through MSE, so Cobalt uses the non-URL SbPlayer path.
Use the media in `mse/media-b/`. In `mse/media/`, 100-110 s comes from a
truncated source segment, and seeking into it gives a decode error and a black screen.

## 1. Before launching

- The Apple TV must be awake and "available":
  `xcrun devicectl list devices | grep TVOS`. If it shows "unavailable", wake
  the TV with the remote and check again.
- The Mac's IP can change. Check it with `ipconfig getifaddr en0`. The launcher
  uses it automatically.
- The fix build (`b448c4ea45fe7` plus the `[ABHIJEET][SEEK]` tracing) is already
  installed on the device, so no install is needed.

## 2. Launch

```
/private/tmp/claude-501/s/861199886679/scratchpad/mse/manual_b.sh
```

It starts a server on `<Mac IP>:18080` for the test root, then launches Cobalt
with `mse-seek-test.html?case=manual&media=mse/media-b/`. It writes the console
log to `seek-investigation-20261209/runs/mse-device-manual-b-<HHMMSS>.log`.
Ctrl-C ends the session and stops the server.

Raw launch, if needed. Start a server on the test root first:

```
xcrun devicectl device process launch --device 98468415-691B-5FA2-8721-5AC9FCC31658 \
  --console --terminate-existing abhijeet.tvos.org.chromium.chrome.unittests.dev \
  "http://<Mac IP>:18080/mse-seek-test.html?case=manual&media=mse/media-b/"
```

## 3. Remote keys

| Key | Action |
|---|---|
| Left / Right | seek -5 / +5 s (stays inside the buffer, the issue 1 case) |
| Down / Up | seek -30 / +30 s |
| Select or Play/Pause | play / pause |

Seeks are clamped to `duration - 0.1` (239.9 s). Playing from there ends the
video (`ended`). Press Left or Down, then Select, to go on.

## 4. On-screen overlay (top left)

- currentTime / duration, readyState, seeking, paused, ended.
- buffered ranges.
- The last seek: target, latency (ms from setting currentTime to `seeked`), and
  readyState at `seeked`.
- Total seeks and the number of early `seeked` events.

What good looks like: readyState 4 (sometimes 3) at `seeked`, and early `seeked` = 0.
An early `seeked` (readyState 2 or less) is the issue 1 symptom.

## 5. Read the log

Set `L` to the log path. Summary counts:

```
L=seek-investigation-20261209/runs/mse-device-manual-b-<HHMMSS>.log
echo "keys=$(grep -a -c 'keydown key' $L) seeks=$(grep -a -c 'WMPI::Seek ' $L) \
done=$(grep -a -c 'SEEK n=[0-9]* done' $L) early=$(grep -a -c EARLY_SEEKED $L) \
handled0=$(grep -a -c 'HANDLED state=0' $L) \
errors=$(grep -a -c -E 'event error|decode failed|OnPlayerError' $L) \
appendErr=$(grep -a -c 'append ERROR' $L)"
```

Per-seek analysis: `python3 seek-investigation-20261209/mse/analyze_mse.py --log $L`

Page timeline only: `grep -a '\[MseSeekTest\]' $L | sed -E 's/.*\[MseSeekTest\] *//; s/", source:.*//'`

Live watch while testing:

```
tail -F $L | grep -a --line-buffered -E 'SEEK n=[0-9]+ done|EARLY_SEEKED|HANDLED state=0|event error|decode failed|append ERROR'
```

### What each trace line means

| Line | Meaning |
|---|---|
| `keydown key=... keyCode=...` | Remote key received by the page |
| `JS sets currentTime = T (seek n=N ... inbuf=...)` | The page started seek N; `inbuf` says whether T was buffered |
| `WMPI::Seek T ready_state=R` | Blink's media player got the seek |
| `StarboardRenderer::Flush buffering_state=B` | Flush at the start of the seek. With the fix, nothing is posted from here |
| `posted task runs) state=0` | A flush HAVE_NOTHING was delivered. Must be 0 with the fix |
| `WMPI::OnBufferingStateChange HANDLED state=0` | That HAVE_NOTHING reached Blink. This is what caused early `seeked` |
| `OnPlayerStatus Prerolling ignored` | SbPlayer is prerolling the new position |
| `OnPlayerStatus Presenting -> post HAVE_ENOUGH` | SbPlayer presents; the seek should end now |
| `FinishSeek -> queue seeked ready_state=R` | Blink fires `seeked`. R must be 3 or 4 |
| `SEEK n=N done ... latencyMs=... rsAtSeeked=...` | The page's per-seek result. `EARLY_SEEKED` marks rsAtSeeked < 3 |
| `append seg=... why=...` | The page appended a segment (`seeking` = for a seek target) |

### Failure signatures

| Symptom | Look for | Likely cause |
|---|---|---|
| Black screen, no more seeks | `decode failed`, `OnPlayerError`, `event error`, then `append ERROR ... error attribute is not null` | Bad media or decoder error; the element is in its error state and the page must be relaunched |
| Seek never ends (overlay shows seeking=true) | `WMPI::Seek` with no later `Presenting` | SbPlayer did not present for that seek; capture the log |
| Early `seeked` | `EARLY_SEEKED`, `HANDLED state=0`, `queue seeked ready_state=2` | Issue 1; must not happen with the fix |
| Key does nothing | `keydown` line with an unmapped keyCode, or no `keydown` | Key mapping in the page |
| Launch fails | `ERROR: ... unable to locate a device` | TV asleep; wake it |
| Launch fails | `Can't assign requested address` in the server log | Mac IP changed; the launcher now reads it from `en0` |
| Session ends after a while | `The connection was invalidated` | The devicectl console link dropped (TV idle or asleep); relaunch |

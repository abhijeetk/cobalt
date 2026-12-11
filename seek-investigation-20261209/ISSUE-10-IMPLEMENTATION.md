# Issue 10: AVPlayerItem notifications off the main thread

- Date: 2026-12-11. Branch `wip/issue-10-tvos-url-player-notifications-on-main`, from
  `main_dec_9` (`ae64fb7e1b852`).
- Fix commit: `0e1315173dc1f` "tvos: Run AVPlayerItem notification handlers on the main queue".
- Line numbers are for `starboard/tvos/shared/media/application_player.mm` on `main_dec_9`
  unless stated otherwise. SDK: Xcode 26, AppleTVSimulator26.5.sdk.
- Issue numbers and sections (D.16, D.17, F) refer to `REPORT.md` on
  `wip/issue-1-starboard-renderer-flush-no-have-nothing`.

## 1. Analysis

### SDK

- `AVPlayerItem.h:23`: "Note that NSNotifications posted by AVPlayerItem may be posted on a
  different thread from the one on which the observer was registered."
- `AVPlayer.h:48-49`: AVPlayer serializes KVO notifications of changes during playback on a
  dispatch queue, the main queue by default. `AVPlayerItem.h:74-76` says the same for the item,
  on the same queue as its player.
- NSNotificationCenter runs a selector-based observer synchronously on the posting thread.

### Every observer and callback in the file

| Callback | Registered | Thread | Fields touched | Before the fix |
|---|---|---|---|---|
| `playbackStalled:` (`AVPlayerItemPlaybackStalledNotification`) | `:360-364` | any thread (`AVPlayerItem.h:23`) | via `updatePlayerState` (`:702-727`): writes `_playerState`, `_errorOccurred`, `_frameWidth`, `_frameHeight`; reads `_ticket`, `_destroyCalled`, `_playerShouldPause`, `_player` | called `updatePlayerState` on the posting thread (`:389-391`) |
| `playerItemDidReachEnd:` (`AVPlayerItemDidPlayToEndTimeNotification`) | `:354-358` | any thread | same | same (`:393-395`) |
| item `status` KVO | `:349-352` | main (`AVPlayerItem.h:74-76`) | none before the hop | already `dispatch_async` to main (`:417-441`) |
| player `status` KVO | `:368-371` | main (`AVPlayer.h:48-49`) | none before the hop | already dispatches to main (`:397-415`) |
| player `rate` KVO | `:372-375` | main | reads `_player` only, then dispatches | already dispatches to main (`:481-493`) |
| `outputObscuredDueToInsufficientExternalProtection` KVO | `:376-381` | main | writes `_insufficientExternalProtection` inline (`:494-525`) | on main by the header; not changed |
| `UIApplicationWillResignActiveNotification` | `:260-264` | main (UIKit) | already dispatches to main (`:294-304`) | not changed |
| `UIApplicationDidBecomeActiveNotification` | `:265-269` | main (UIKit) | writes `_playerShouldPause` (`:306-308`) | not changed |
| asset `loadValuesAsynchronouslyForKeys:` completion | `:317-341` | any | none before the hop | already dispatches to main |
| `AVContentKeySessionDelegate` | `:254-255` | `keySessionQueue` | `_drmSystem`, `_pendingKeyRequests` (under its lock), callbacks under `@synchronized(self)` | not part of issue 10; not changed |
| seek completion handler | `:633-642` | not documented (`AVPlayer.h:351-353`); main in 107/107 runs | `updatePlayerState(Presenting)` | in the seek region; not changed (see section 6) |

Conclusion: the only callbacks that may run off main and touch the player state are the two
AVPlayerItem notifications. Every other caller of `updatePlayerState` runs on main:
`reportInitializedIfPrepared` (`:443-452`, called from main blocks and from
`assetTracksLoadedForAsset`, itself on main), `setCurrentMediaTime` (`:631`, reached from the
`seekTo:ticket:` main block, `:646-656`). `_ticket` is written only in that main block (`:654`).

## 2. Test (red first)

New nplb test file `starboard/nplb/url_player_item_notification_test.mm`, tvOS only, added next
to `url_player_create_test.cc` in `starboard/nplb/BUILD.gn`. It uses the same bundled fixture
(`bear-1280x720.mp4`).

What it does:
1. Creates a URL player and waits for Initialized.
2. On the test thread (the main thread on tvOS, `RunTestsFromIOSApp`), it gets the real
   `AVPlayerItem` through existing platform API: `SBDPlayerManager
   applicationPlayerForStarboardPlayer:`, then `view.layer` (an `AVPlayerLayer`), then
   `player.currentItem`. No production test hook was added.
3. Posts the notification for that item from a global dispatch queue, which is what
   `AVPlayerItem.h:23` allows AVFoundation to do.
4. Waits for the matching state (Prerolling or EndOfStream) and checks that the status callback
   ran on the main thread. The status callback is called synchronously from
   `updatePlayerState`, so its thread is the thread that wrote the state.

Tests:
- `SbUrlPlayerItemNotificationTest.PlaybackStalledFromBackgroundIsReportedOnMainThread`
- `SbUrlPlayerItemNotificationTest.DidPlayToEndFromBackgroundIsReportedOnMainThread`

Red run, before the fix (simulator, `nplb-red-1.log`):

```
URL player state 0 ticket 0 on_main_thread 1      (tid 259, Initialized)
URL player state 1 ticket 0 on_main_thread 0      (tid 19203, Prerolling)
url_player_item_notification_test.mm:167: Failure  Value of: event.on_main_thread  Actual: false
URL player state 3 ticket 0 on_main_thread 0      (tid 7171, EndOfStream)
url_player_item_notification_test.mm:183: Failure  Value of: event.on_main_thread  Actual: false
```

Both fail for the logical reason: the state is written and reported on the thread that posted
the notification.

Limits of the test:
- It proves where the state update runs, not that a data race happens. A race is not asserted
  directly; Thread Sanitizer is not available in this build config.
- It is a platform test that uses tvOS classes, placed in nplb because nplb already holds the
  tvOS URL player tests and the fixture. `starboard/tvos/shared:starboard_platform_tests` would
  be the more natural home, but it links into `starboard_unittests`, which has no MP4 fixture and
  is not built in this out dir. The owner may prefer to move it.

## 3. Fix

`playbackStalled:` and `playerItemDidReachEnd:` now call a new
`updatePlayerStateOnMainThread:`:
- on the main thread, it calls `updatePlayerState:` in place;
- otherwise it `dispatch_async`es to the main queue with a weak reference, as the seek completion
  handler does, and the block calls `updatePlayerState:`.

So `updatePlayerState` and the fields it writes are only touched on main, where `_ticket` is
written. No lock was added.

Why not always `dispatch_async`: a notification that already arrives on main, the only case
observed (section F: 2 of 2), would be deferred behind work already queued on main. If a
`seekTo:ticket:` block is queued (the StarboardRenderer thread dispatches it, `:646`), it runs
first, sets `_ticket` to the new ticket (`:654`) and reports Prerolling. Then the deferred
EndOfStream would be reported with the new ticket. The bridge accepts a status whose ticket
equals its current one (`sbplayer_bridge.cc:1232`, REPORT B9), so a stale EndOfStream would
reach `StarboardRenderer::OnPlayerStatus` and `OnEnded()` after the seek. Without the deferral,
EndOfStream is reported with the old ticket first and dropped, because `PrepareForSeek` already
bumped the bridge ticket before the seek was dispatched. Handling main-thread notifications in
place keeps the observed ordering exactly as it was.

The off-main case still has that window: a notification from another thread is not ordered
against a seek block, before or after the fix. Before the fix the handler read `_ticket`
concurrently, so either ticket (or a torn read) was possible. After the fix the read is ordered
on main and the status carries whatever ticket is current when the block runs. Removing the
window would need a ticket for the notification itself, which AVFoundation does not provide.
This is the same "ticket read at send time" pattern as issue 3, and it is left as is.

Why not `dispatch_sync` (as `onApplicationMainThread` in `defines.h` does): it would make the
AVFoundation thread wait for main. Main makes synchronous AVPlayer calls that can wait on
AVFoundation internals (issue 4 measured 27-600 ms), so a sync hop risks a deadlock.

Shutdown: `destroyUrlPlayer:` disables callbacks synchronously under `@synchronized` and then
dispatches `destroy` to main (`player_manager.mm:64-76`). `destroy` sets `_destroyCalled` before
removing the observers (`:684-689`). A dispatched block that runs:
- before `destroy`: callbacks are already disabled, so nothing is reported; `updatePlayerState`
  may call `[_player pause]` only for Presenting, which these handlers never pass;
- after `destroy`: `updatePlayerState` returns on `_destroyCalled` (`:703`);
- after the object is freed: `weakSelf` is nil and the message is a no-op.

## 4. Green runs

After the fix, filter `SbUrlPlayerItemNotificationTest.*:SbUrlPlayer*:SbPlayerUrlTest.*`
(9 tests: the 2 new ones, `SbUrlPlayerPrepareTest.*` and `SbPlayerUrlTest.*`), 3 runs:
`PASSED 9 tests` each time. The new tests log `on_main_thread 1` for Prerolling and
EndOfStream. One more run after removing the temporary logs: `PASSED 9 tests`.

Build: `ninja -C out/tvos-arm64-simulator_qa cobalt nplb media_unittests -j14`, exit 0.

## 5. Stall and end-of-stream page runs

Run on the simulator with the fix plus temporary `[ABHIJEET]` logs (thread and ticket in
`updatePlayerStateOnMainThread:` and `updatePlayerState:`). The logs were never committed.

- Stall: `hls-seek-ticket-test.html?src=<stall_proxy2.py 4 60 on :8091>&start=1&watch=80`.
  `item notification state=1 main=1`, then `updatePlayerState state=1 ticket=5 main=1`.
  currentTime froze at 40.15 s for the rest of the watch, as in `sim-stall-proxy4.log`
  (issue 9, unchanged).
- End: `start=625&watch=20`. `item notification state=3 main=1`, then
  `updatePlayerState state=3 ticket=5 main=1`; the page got `pause` at t=634.60 and currentTime
  stayed at 634.60, as before.

Both notifications again arrived on main (now 4 of 4 across sessions), took the in-place path,
and the page behaved as before. I started the stall proxy for the run and stopped it afterwards;
the page server on :8080 was already running.

## 6. Clean apply onto the issue 1 branch

`git apply --cached --check` of the fix commit against a temporary index:
- `b448c4ea45fe7` (tip of the fix commits: PR 14549, the issue 4 commits, the issue 1 Flush
  fix): applies cleanly. `updatePlayerState:` has the same signature there.
- `3e8a172f98154` (notes commit): applies cleanly.
- `ec153c46b89fc` (DO NOT SUBMIT tracing) and the branch tip: conflict in
  `application_player.mm` at `playbackStalled:` / `playerItemDidReachEnd:`, because the tracing
  adds `[ABHIJEET][SEEK]` log lines inside both handlers. The conflict is with the tracing only;
  resolving it means keeping both the log line and the new call.

## 7. Not verified, or left out on purpose

- Off-main delivery by AVFoundation itself was never observed; the tests simulate it.
- Fields written on main and still read on the StarboardRenderer thread without a lock
  (`_playerState`, `_errorOccurred`, `_frameWidth`, `_frameHeight` in `duration` and
  `SbPlayerGetInfo`; `_totalFrames`; `_player`; `_insufficientExternalProtection` in
  `hdcpState`) are unchanged. That is the existing pattern for main-thread writes and is outside
  this change (REPORT D.17).
- The seek completion handler's queue is not documented (`AVPlayer.h:351-353`). It is in the seek
  region that the other fixes change, so it is not touched here.
- Apple TV: not run.
- Whether the nplb location of the test is acceptable to reviewers (section 2).

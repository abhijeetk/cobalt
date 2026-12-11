#!/bin/bash
# Manual MSE session on the Apple TV with the intact media (mse/media-b/).
DEV=98468415-691B-5FA2-8721-5AC9FCC31658
BUNDLE=abhijeet.tvos.org.chromium.chrome.unittests.dev
IP=${IP:-$(ipconfig getifaddr en0)}
ROOT=/Users/abhijeet/Desktop/upstream-v1/test-pages/hls-urlplayer
S=/private/tmp/claude-501/s/861199886679/scratchpad/mse
LOG=/Users/abhijeet/code/cobalt-github/src/seek-investigation-20261209/runs/mse-device-manual-b-$(date +%H%M%S).log
(cd $ROOT && exec python3 -m http.server 18080 --bind $IP > $S/server-18080-b.log 2>&1) &
SP=$!
trap 'kill $SP 2>/dev/null' EXIT
for i in $(seq 1 20); do sleep 0.5; curl -sf -o /dev/null http://$IP:18080/mse/media-b/manifest.json && break; done
curl -sf -o /dev/null http://$IP:18080/mse/media-b/manifest.json || { echo SERVER_FAILED on $IP; exit 1; }
URL="http://$IP:18080/mse-seek-test.html?case=manual&media=mse/media-b/"
echo "URL=$URL" > $LOG
echo "log $LOG server $SP"
xcrun devicectl device process launch --device $DEV --console --terminate-existing $BUNDLE "$URL" >> $LOG 2>&1

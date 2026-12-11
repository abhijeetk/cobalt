#!/bin/bash
# Usage: mse_dev.sh <tag> [cases...]       automated cases, RUNS launches each
#        mse_dev.sh <tag> manual           one manual session (Apple TV remote)
# Adapted from seekend/measure_end_dev.sh. Runs mse-seek-test.html (MSE,
# non-URL SbPlayer path) on the Apple TV, served from $IP:18080.
# Logs: runs/mse-<tag>-<case>-<n>.log; manual: runs/mse-<tag>-manual-<HHMMSS>.log.
# Env: SKIP_INSTALL=1 keeps the installed app (the fix build is already on the
#      device). RUNS=N launches per case (default 3). PAGE_RUNS=N adds &runs=N.
# If nothing listens on $IP:18080, a python http.server is started on the test
# root for this script and stopped at the end; a server that was already
# running is left alone.
TAG=$1; shift
CASES=${*:-inbuf outbuf rapid paused end}
RUNS=${RUNS:-3}
DEV=98468415-691B-5FA2-8721-5AC9FCC31658
BUNDLE=abhijeet.tvos.org.chromium.chrome.unittests.dev
S=/private/tmp/claude-501/s/861199886679/scratchpad/mse
IP=192.168.1.6
ROOT=/Users/abhijeet/Desktop/upstream-v1/test-pages/hls-urlplayer
PAGE=http://$IP:18080/mse-seek-test.html
DST=/Users/abhijeet/code/cobalt-github/src/seek-investigation-20261209/runs
mkdir -p $S/runs
cd /Users/abhijeet/code/cobalt-github/src

# Test server.
SERVER_PID=
if ! curl -sf -o /dev/null http://$IP:18080/mse/media/manifest.json; then
  if lsof -nP -iTCP:18080 -sTCP:LISTEN >/dev/null 2>&1; then
    echo "port 18080 is in use but does not serve $ROOT; stop"; exit 1
  fi
  (cd $ROOT && exec python3 -m http.server 18080 --bind $IP > $S/server-18080.log 2>&1) &
  SERVER_PID=$!
  for i in $(seq 1 20); do sleep 0.5; curl -sf -o /dev/null http://$IP:18080/mse/media/manifest.json && break; done
  curl -sf -o /dev/null http://$IP:18080/mse/media/manifest.json || { echo SERVER_FAILED; kill $SERVER_PID; exit 1; }
  echo "started server pid $SERVER_PID on $IP:18080"
fi
cleanup() { [ -n "$SERVER_PID" ] && kill $SERVER_PID 2>/dev/null && echo "stopped server pid $SERVER_PID"; }
trap cleanup EXIT

if [ "$SKIP_INSTALL" != 1 ]; then
  xcrun devicectl device install app --device $DEV out/tvos-arm64-device_qa/cobalt.app > $S/install-$TAG.log 2>&1 || { echo INSTALL_FAILED; tail -20 $S/install-$TAG.log; exit 1; }
  echo "installed $(stat -f %Sm out/tvos-arm64-device_qa/cobalt.app/cobalt)"
fi

terminate_app() {
  APID=$(xcrun devicectl device info processes --device $DEV 2>/dev/null | grep -E 'cobalt.app/cobalt' | awk '{print $1}' | head -1)
  [ -n "$APID" ] && xcrun devicectl device process terminate --device $DEV --pid $APID >/dev/null 2>&1
}

if [ "$CASES" = manual ]; then
  LOG=$DST/mse-$TAG-manual-$(date +%H%M%S).log
  URL="$PAGE?case=manual"
  echo "URL=$URL" > $LOG
  echo "manual session: log $LOG; press Ctrl-C here to end it"
  trap 'echo; echo ending manual session; terminate_app; cleanup; exit 0' INT
  xcrun devicectl device process launch --device $DEV --console --terminate-existing $BUNDLE "$URL" >> $LOG 2>&1
  terminate_app
  exit 0
fi

for c in $CASES; do
  for n in $(seq 1 $RUNS); do
    LOG=$S/runs/mse-$TAG-$c-$n.log
    URL="$PAGE?case=$c"
    [ -n "$PAGE_RUNS" ] && URL="$URL&runs=$PAGE_RUNS"
    echo "URL=$URL" > $LOG
    xcrun devicectl device process launch --device $DEV --console --terminate-existing $BUNDLE "$URL" >> $LOG 2>&1 &
    PID=$!
    for i in $(seq 1 150); do sleep 1; if grep -q "Summary:" $LOG; then sleep 2; break; fi; if ! kill -0 $PID 2>/dev/null; then break; fi; done
    kill -INT $PID >/dev/null 2>&1; sleep 2; kill $PID >/dev/null 2>&1; wait $PID 2>/dev/null
    terminate_app
    cp $LOG $DST/mse-$TAG-$c-$n.log
    echo "$TAG $c $n: $(grep -o 'RESULT case=[a-z]* [A-Z]*.*' $LOG | head -1 | cut -c1-160)"
  done
done
echo ALL_DONE

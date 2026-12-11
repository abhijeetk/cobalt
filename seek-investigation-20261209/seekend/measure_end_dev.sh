#!/bin/bash
# Usage: measure_end_dev.sh <tag> [cases...]
# Adapted from impl-device/measure_dev.sh and run_dev.sh. Installs
# out/tvos-arm64-device_qa/cobalt.app on the Apple TV and runs
# seek-end-test.html, 3 launches per case, served from 192.168.1.6:18080.
# Logs go to runs/seekend-<tag>-<case>-<n>.log (tag: device).
TAG=$1; shift
CASES=${*:-endplay nearplay endpaused nearpaused pausedmid endthenmid}
DEV=98468415-691B-5FA2-8721-5AC9FCC31658
BUNDLE=abhijeet.tvos.org.chromium.chrome.unittests.dev
S=/private/tmp/claude-501/s/861199886679/scratchpad/seekend
IP=192.168.1.6
PAGE=http://$IP:18080/seek-end-test.html
SRC=http://$IP:18080/streams/x36xhzz/x36xhzz.m3u8
DST=/Users/abhijeet/code/cobalt-github/src/seek-investigation-20261209/runs
mkdir -p $S/runs
cd /Users/abhijeet/code/cobalt-github/src
if [ "$SKIP_INSTALL" != 1 ]; then
  xcrun devicectl device install app --device $DEV out/tvos-arm64-device_qa/cobalt.app > $S/install-$TAG.log 2>&1 || { echo INSTALL_FAILED; tail -20 $S/install-$TAG.log; exit 1; }
  echo "installed $(stat -f %Sm out/tvos-arm64-device_qa/cobalt.app/cobalt)"
fi
for c in $CASES; do
  for n in 1 2 3; do
    LOG=$S/runs/seekend-$TAG-$c-$n.log
    URL="$PAGE?case=$c&src=$SRC"
    echo "URL=$URL" > $LOG
    xcrun devicectl device process launch --device $DEV --console --terminate-existing $BUNDLE "$URL" >> $LOG 2>&1 &
    PID=$!
    for i in $(seq 1 90); do sleep 1; if grep -q "Summary:" $LOG; then sleep 2; break; fi; if ! kill -0 $PID 2>/dev/null; then break; fi; done
    kill -INT $PID >/dev/null 2>&1; sleep 2; kill $PID >/dev/null 2>&1; wait $PID 2>/dev/null
    APID=$(xcrun devicectl device info processes --device $DEV 2>/dev/null | grep -E 'cobalt.app/cobalt' | awk '{print $1}' | head -1)
    [ -n "$APID" ] && xcrun devicectl device process terminate --device $DEV --pid $APID >/dev/null 2>&1
    cp $LOG $DST/seekend-$TAG-$c-$n.log
    echo "$TAG $c $n: $(grep -o 'RESULT case=[a-z]* [A-Z]*' $LOG | head -1)"
  done
done
echo ALL_DONE

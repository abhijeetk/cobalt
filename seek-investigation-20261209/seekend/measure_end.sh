#!/bin/bash
# Usage: measure_end.sh <tag> [cases...]
# Adapted from impl/measure.sh. Installs out/tvos-arm64-simulator_qa/cobalt.app
# on the simulator and runs seek-end-test.html, 3 launches per case.
# Logs go to runs/seekend-<tag>-<case>-<n>.log (tag: sim, sim-base).
# Env: SKIP_INSTALL=1 to keep the installed app.
TAG=$1; shift
CASES=${*:-endplay nearplay endpaused nearpaused pausedmid endthenmid}
S=/private/tmp/claude-501/s/861199886679/scratchpad/seekend
UDID=011B3A91-D628-43E8-969E-671832900A4B
BUNDLE=dev.cobalt.tvos
PAGE=http://127.0.0.1:8080/seek-end-test.html
SRC=http://127.0.0.1:8080/streams/x36xhzz/x36xhzz.m3u8
DST=/Users/abhijeet/code/cobalt-github/src/seek-investigation-20261209/runs
mkdir -p $S/runs
cd /Users/abhijeet/code/cobalt-github/src
xcrun simctl boot $UDID > $S/boot-$TAG.log 2>&1
if [ "$SKIP_INSTALL" != 1 ]; then
  xcrun simctl install $UDID out/tvos-arm64-simulator_qa/cobalt.app > $S/install-$TAG.log 2>&1 || { echo INSTALL_FAILED; exit 1; }
  echo "installed $(stat -f %Sm out/tvos-arm64-simulator_qa/cobalt.app/cobalt)"
fi
for c in $CASES; do
  for n in 1 2 3; do
    LOG=$S/runs/seekend-$TAG-$c-$n.log
    URL="$PAGE?case=$c&src=$SRC"
    echo "URL=$URL" > $LOG
    xcrun simctl launch --console-pty --terminate-running-process $UDID $BUNDLE "$URL" >> $LOG 2>&1 &
    PID=$!
    for i in $(seq 1 60); do sleep 1; if grep -q "Summary:" $LOG; then sleep 2; break; fi; done
    xcrun simctl terminate $UDID $BUNDLE >/dev/null 2>&1; kill $PID >/dev/null 2>&1; wait $PID 2>/dev/null
    cp $LOG $DST/seekend-$TAG-$c-$n.log
    echo "$TAG $c $n: $(grep -o 'RESULT case=[a-z]* [A-Z]*' $LOG | head -1)"
  done
done
echo ALL_DONE

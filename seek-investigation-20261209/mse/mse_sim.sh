#!/bin/bash
# Usage: mse_sim.sh <tag> [cases...]
# Adapted from seekend/measure_end.sh. Installs out/tvos-arm64-simulator_qa/cobalt.app
# on the simulator and runs mse-seek-test.html (MSE, non-URL SbPlayer path),
# N launches per case (env RUNS, default 3).
# Logs go to runs/mse-<tag>-<case>-<n>.log (tag: sim, sim-base).
# Env: SKIP_INSTALL=1 to keep the installed app. PAGE_RUNS=N adds &runs=N.
# Manual mode: CASES=manual is not supported here (it has no Summary line).
TAG=$1; shift
CASES=${*:-inbuf outbuf rapid paused end}
RUNS=${RUNS:-3}
S=/private/tmp/claude-501/s/861199886679/scratchpad/mse
UDID=011B3A91-D628-43E8-969E-671832900A4B
BUNDLE=dev.cobalt.tvos
PAGE=http://127.0.0.1:8080/mse-seek-test.html
DST=/Users/abhijeet/code/cobalt-github/src/seek-investigation-20261209/runs
mkdir -p $S/runs
cd /Users/abhijeet/code/cobalt-github/src
curl -sf -o /dev/null http://127.0.0.1:8080/mse/media/manifest.json || { echo "SERVER_NOT_SERVING_MSE_MEDIA on 127.0.0.1:8080"; exit 1; }
xcrun simctl boot $UDID > $S/boot-$TAG.log 2>&1
if [ "$SKIP_INSTALL" != 1 ]; then
  xcrun simctl install $UDID out/tvos-arm64-simulator_qa/cobalt.app > $S/install-$TAG.log 2>&1 || { echo INSTALL_FAILED; exit 1; }
  echo "installed $(stat -f %Sm out/tvos-arm64-simulator_qa/cobalt.app/cobalt)"
fi
for c in $CASES; do
  for n in $(seq 1 $RUNS); do
    LOG=$S/runs/mse-$TAG-$c-$n.log
    URL="$PAGE?case=$c"
    [ -n "$PAGE_RUNS" ] && URL="$URL&runs=$PAGE_RUNS"
    echo "URL=$URL" > $LOG
    xcrun simctl launch --console-pty --terminate-running-process $UDID $BUNDLE "$URL" >> $LOG 2>&1 &
    PID=$!
    for i in $(seq 1 120); do sleep 1; if grep -q "Summary:" $LOG; then sleep 2; break; fi; done
    xcrun simctl terminate $UDID $BUNDLE >/dev/null 2>&1; kill $PID >/dev/null 2>&1; wait $PID 2>/dev/null
    cp $LOG $DST/mse-$TAG-$c-$n.log
    echo "$TAG $c $n: $(grep -o 'RESULT case=[a-z]* [A-Z]*.*' $LOG | head -1 | cut -c1-160)"
  done
done
echo ALL_DONE

#!/bin/bash
# Runs the seek page cases on the simulator and copies logs to runs/wip-sim-*.log.
S=/private/tmp/claude-501/s/861199886679/scratchpad
UDID=011B3A91-D628-43E8-969E-671832900A4B
PB=http://127.0.0.1:8090/probe.html
SRC=http://127.0.0.1:8080/streams/x36xhzz/x36xhzz.m3u8
DST=/Users/abhijeet/code/cobalt-github/src/seek-investigation-20261209/runs
cd /Users/abhijeet/code/cobalt-github/src
xcrun simctl boot $UDID > /dev/null 2>&1
xcrun simctl install $UDID out/tvos-arm64-simulator_qa/cobalt.app || { echo INSTALL_FAILED; exit 1; }
for c in single double triple; do
  for n in 1 2 3; do
    $S/run_sim.sh wip-$c-$n "case=$c&runs=3"
    cp $S/runs/sim-wip-$c-$n.log $DST/wip-sim-$c-$n.log
  done
done
$S/run_url.sh wip-destroy "$PB?case=destroy&src=$SRC" 60 "Summary:"
cp $S/runs/sim-wip-destroy.log $DST/wip-sim-destroy.log
$S/run_url.sh wip-pauseplay "$PB?case=pauseplay&src=$SRC" 60 "Summary:"
cp $S/runs/sim-wip-pauseplay.log $DST/wip-sim-pauseplay.log
echo ALL_DONE

#!/bin/bash
# Usage: measure.sh <config>
# Installs the current cobalt.app and runs the seek page cases and probes.
# Logs are copied to seek-investigation-20261209/runs/impl-<config>-*.log.
CFG=$1
S=/private/tmp/claude-501/s/861199886679/scratchpad
UDID=011B3A91-D628-43E8-969E-671832900A4B
PB=http://127.0.0.1:8090/probe.html
SRC=http://127.0.0.1:8080/streams/x36xhzz/x36xhzz.m3u8
DST=/Users/abhijeet/code/cobalt-github/src/seek-investigation-20261209/runs
cd /Users/abhijeet/code/cobalt-github/src
xcrun simctl boot $UDID > $S/impl/boot-$CFG.log 2>&1
xcrun simctl install $UDID out/tvos-arm64-simulator_qa/cobalt.app > $S/impl/install-$CFG.log 2>&1 || { echo INSTALL_FAILED; exit 1; }
echo "installed $(stat -f %Sm out/tvos-arm64-simulator_qa/cobalt.app/cobalt)"
for c in single double triple; do
  for n in 1 2 3; do
    $S/run_sim.sh impl-$CFG-$c-$n "case=$c&runs=3"
    cp $S/runs/sim-impl-$CFG-$c-$n.log $DST/impl-$CFG-$c-$n.log
  done
done
$S/run_url.sh impl-$CFG-destroy "$PB?case=destroy&src=$SRC" 60 "Summary:"
cp $S/runs/sim-impl-$CFG-destroy.log $DST/impl-$CFG-destroy.log
$S/run_url.sh impl-$CFG-pauseplay "$PB?case=pauseplay&src=$SRC" 60 "Summary:"
cp $S/runs/sim-impl-$CFG-pauseplay.log $DST/impl-$CFG-pauseplay.log
echo ALL_DONE

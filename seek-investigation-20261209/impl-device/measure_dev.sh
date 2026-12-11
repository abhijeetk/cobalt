#!/bin/bash
# Usage: measure_dev.sh <config>
# Installs out/tvos-arm64-device_qa/cobalt.app on the Apple TV and runs the
# seek page cases (3 launches x case=single|double|triple, runs=3 each) plus the
# destroy and pauseplay probes. Logs go to runs/device-<config>-<case>[-n].log.
CFG=$1
DEV=98468415-691B-5FA2-8721-5AC9FCC31658
D=/private/tmp/claude-501/s/861199886679/scratchpad/impl-device
IP=192.168.1.6
PAGE=http://$IP:18080/hls-seek-ticket-test.html
PB=http://$IP:18090/probe.html
SRC=http://$IP:18080/streams/x36xhzz/x36xhzz.m3u8
DST=/Users/abhijeet/code/cobalt-github/src/seek-investigation-20261209/runs
cd /Users/abhijeet/code/cobalt-github/src
if [ "$SKIP_INSTALL" != 1 ]; then
xcrun devicectl device install app --device $DEV out/tvos-arm64-device_qa/cobalt.app > $D/install-$CFG.log 2>&1 || { echo INSTALL_FAILED; tail -20 $D/install-$CFG.log; exit 1; }
echo "installed $(stat -f %Sm out/tvos-arm64-device_qa/cobalt.app/cobalt)"
fi
for c in ${CASES:-single double triple}; do
  for n in 1 2 3; do
    $D/run_dev.sh $CFG-$c-$n "$PAGE?src=$SRC&case=$c&runs=3" 240 "Summary:"
    cp $D/runs/dev-$CFG-$c-$n.log $DST/device-$CFG-$c-$n.log
  done
done
if [ "$SKIP_PROBES" != 1 ]; then
$D/run_dev.sh $CFG-destroy "$PB?case=destroy&src=$SRC" 60 "Summary:"
cp $D/runs/dev-$CFG-destroy.log $DST/device-$CFG-destroy.log
$D/run_dev.sh $CFG-pauseplay "$PB?case=pauseplay&src=$SRC" 60 "Summary:"
cp $D/runs/dev-$CFG-pauseplay.log $DST/device-$CFG-pauseplay.log
fi
echo ALL_DONE

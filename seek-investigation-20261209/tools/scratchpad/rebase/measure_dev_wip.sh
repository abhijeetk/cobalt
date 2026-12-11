#!/bin/bash
# Installs the device cobalt.app and runs the seek page cases and probes;
# logs are copied to runs/wip-device-*.log.
DEV=98468415-691B-5FA2-8721-5AC9FCC31658
D=/private/tmp/claude-501/s/861199886679/scratchpad/impl-device
IP=192.168.1.6
PAGE=http://$IP:18080/hls-seek-ticket-test.html
PB=http://$IP:18090/probe.html
SRC=http://$IP:18080/streams/x36xhzz/x36xhzz.m3u8
DST=/Users/abhijeet/code/cobalt-github/src/seek-investigation-20261209/runs
cd /Users/abhijeet/code/cobalt-github/src
xcrun devicectl device install app --device $DEV out/tvos-arm64-device_qa/cobalt.app > $D/install-wip.log 2>&1 || { echo INSTALL_FAILED; tail -20 $D/install-wip.log; exit 1; }
for c in single double triple; do
  for n in 1 2 3; do
    $D/run_dev.sh wip-$c-$n "$PAGE?src=$SRC&case=$c&runs=3" 240 "Summary:"
    cp $D/runs/dev-wip-$c-$n.log $DST/wip-device-$c-$n.log
    grep -qi 'asleep' $DST/wip-device-$c-$n.log && { echo ASLEEP; exit 2; }
  done
done
$D/run_dev.sh wip-destroy "$PB?case=destroy&src=$SRC" 60 "Summary:"
cp $D/runs/dev-wip-destroy.log $DST/wip-device-destroy.log
$D/run_dev.sh wip-pauseplay "$PB?case=pauseplay&src=$SRC" 60 "Summary:"
cp $D/runs/dev-wip-pauseplay.log $DST/wip-device-pauseplay.log
echo ALL_DONE

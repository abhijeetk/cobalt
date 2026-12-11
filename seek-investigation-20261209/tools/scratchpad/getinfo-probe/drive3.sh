#!/bin/bash
S=/private/tmp/claude-501/s/861199886679/scratchpad
P=http://127.0.0.1:8080/hls-seek-ticket-test.html
cd /Users/abhijeet/code/cobalt-github/src
until grep -q ALL_DONE $S/getinfo-probe/drive2.out; do sleep 5; done
xcrun simctl install 011B3A91-D628-43E8-969E-671832900A4B out/tvos-arm64-simulator_qa/cobalt.app > $S/getinfo-probe/install3.log 2>&1 || { echo INSTALL_FAILED; exit 1; }
echo installed
SIMCTL_CHILD_ABH_PROBE=xrfirst $S/run_sim.sh getinfo-xrfirst-single "case=single&runs=3"
SIMCTL_CHILD_ABH_PROBE=gidatefirst $S/run_sim.sh getinfo-gidatefirst-single "case=single&runs=3"
python3 -I $S/proxy/date_proxy.py > $S/proxy/getinfo-date3.log 2>&1 &
DP=$!; sleep 1
SIMCTL_CHILD_ABH_PROBE=gidatefirst $S/run_url.sh getinfo-date-gidatefirst "$P?src=http://127.0.0.1:8092/streams/x36xhzz/x36xhzz.m3u8&case=single&runs=3" 240 "Summary:"
kill $DP
echo ALL_DONE

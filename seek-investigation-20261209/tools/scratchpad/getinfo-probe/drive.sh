#!/bin/bash
S=/private/tmp/claude-501/s/861199886679/scratchpad
P=http://127.0.0.1:8080/hls-seek-ticket-test.html
SRC=http://127.0.0.1:8080/streams/x36xhzz/x36xhzz.m3u8
cd /Users/abhijeet/code/cobalt-github/src
xcrun simctl install 011B3A91-D628-43E8-969E-671832900A4B out/tvos-arm64-simulator_qa/cobalt.app > $S/getinfo-probe/install.log 2>&1 || { echo INSTALL_FAILED; exit 1; }
echo "installed"
SIMCTL_CHILD_ABH_PROBE=tb $S/run_sim.sh getinfo-tb-single "case=single&runs=3"
SIMCTL_CHILD_ABH_PROBE=tb $S/run_sim.sh getinfo-tb-double "case=double&runs=3"
SIMCTL_CHILD_ABH_PROBE=tb $S/run_sim.sh getinfo-tb-triple "case=triple&runs=3"
SIMCTL_CHILD_ABH_PROBE=obs $S/run_sim.sh getinfo-obs-single "case=single&runs=3"
SIMCTL_CHILD_ABH_PROBE=obs,obsreads $S/run_sim.sh getinfo-obsreads-single "case=single&runs=3"
SIMCTL_CHILD_ABH_PROBE=main $S/run_sim.sh getinfo-main-single "case=single&runs=3"
SIMCTL_CHILD_ABH_PROBE=obs,obsreads $S/run_url.sh getinfo-obs-end "$P?src=$SRC&start=625&watch=20" 120 "Watch done"
python3 -I $S/proxy/stall_proxy2.py 4 60 > $S/proxy/getinfo-stall.log 2>&1 &
SP=$!; sleep 1
SIMCTL_CHILD_ABH_PROBE=obs,obsreads $S/run_url.sh getinfo-obs-stall "$P?src=http://127.0.0.1:8091/streams/x36xhzz/x36xhzz.m3u8&start=1&watch=80" 200 "Watch done"
kill $SP
python3 -I $S/proxy/date_proxy.py > $S/proxy/getinfo-date.log 2>&1 &
DP=$!; sleep 1
SIMCTL_CHILD_ABH_PROBE=tb,obs,obsreads $S/run_url.sh getinfo-date-tbobs "$P?src=http://127.0.0.1:8092/streams/x36xhzz/x36xhzz.m3u8&case=single&runs=3" 240 "Summary:"
SIMCTL_CHILD_ABH_PROBE=main $S/run_url.sh getinfo-date-main "$P?src=http://127.0.0.1:8092/streams/x36xhzz/x36xhzz.m3u8&case=single&runs=3" 240 "Summary:"
kill $DP
SIMCTL_CHILD_ABH_PROBE=obs,obsreads $S/run_url.sh getinfo-obs-destroy "http://127.0.0.1:8090/probe.html?case=destroy&src=$SRC" 60 "XXXX_NO_STOP"
echo ALL_DONE

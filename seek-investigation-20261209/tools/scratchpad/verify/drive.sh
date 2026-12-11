#!/bin/bash
S=/private/tmp/claude-501/s/861199886679/scratchpad
P=http://127.0.0.1:8080/hls-seek-ticket-test.html
PB=http://127.0.0.1:8090/probe.html
SRC=http://127.0.0.1:8080/streams/x36xhzz/x36xhzz.m3u8
cd /Users/abhijeet/code/cobalt-github/src
xcrun simctl boot 011B3A91-D628-43E8-969E-671832900A4B > $S/verify/boot.log 2>&1
xcrun simctl install 011B3A91-D628-43E8-969E-671832900A4B out/tvos-arm64-simulator_qa/cobalt.app > $S/verify/install.log 2>&1 || { echo INSTALL_FAILED; exit 1; }
echo installed
# Item 0
for c in single double triple; do SIMCTL_CHILD_ABH_PROBE=first0 $S/run_sim.sh verify-first0-$c "case=$c&runs=3"; done
# Item 1
SIMCTL_CHILD_ABH_PROBE=tb $S/run_sim.sh verify-tb-single "case=single&runs=3"
SIMCTL_CHILD_ABH_PROBE=tb $S/run_sim.sh verify-tb-triple "case=triple&runs=3"
# Item 2
SIMCTL_CHILD_ABH_PROBE=ctpoll $S/run_url.sh verify-ctpoll-pauseplay "$PB?case=pauseplay&src=$SRC" 60 "Summary:"
SIMCTL_CHILD_ABH_PROBE=ctpoll $S/run_url.sh verify-ctpoll-pausedseek "$PB?case=pausedseek&src=$SRC" 60 "Summary:"
SIMCTL_CHILD_ABH_PROBE=ctpoll $S/run_sim.sh verify-ctpoll-single "case=single&runs=3"
# Item 3
SIMCTL_CHILD_ABH_PROBE=ratelag,tbpoll,tb $S/run_url.sh verify-ratelag-pauseplay "$PB?case=pauseplay&src=$SRC" 60 "Summary:"
SIMCTL_CHILD_ABH_PROBE=ratelag,tbpoll $S/run_sim.sh verify-ratelag-single "case=single&runs=3"
# Item 6
SIMCTL_CHILD_ABH_PROBE=cancelseek $S/run_url.sh verify-cancelseek-seekonly "$PB?case=seekonly&src=$SRC" 40 "Summary:"
SIMCTL_CHILD_ABH_PROBE=cancelseek $S/run_sim.sh verify-cancelseek-single "case=single&runs=2" 120
python3 -I $S/proxy/fail_proxy.py 4 > $S/proxy/verify-fail.log 2>&1 &
FP=$!; sleep 1
$S/run_url.sh verify-failproxy-seekonly "$PB?case=seekonly&src=http://127.0.0.1:8093/streams/x36xhzz/x36xhzz.m3u8" 40 "Summary:"
kill $FP
# Item 5
python3 -I $S/proxy/stall_proxy2.py 3 0.6 > $S/proxy/verify-latency.log 2>&1 &
LP=$!; sleep 1
SIMCTL_CHILD_ABH_PROBE=tb $S/run_url.sh verify-slow-latency-single "$P?src=http://127.0.0.1:8091/streams/x36xhzz/x36xhzz.m3u8&case=single&runs=3" 240 "Summary:"
kill $LP
for i in $(seq 1 12); do yes > /dev/null & echo $! >> $S/verify/yes.pids; done
SIMCTL_CHILD_ABH_PROBE=tb $S/run_sim.sh verify-slow-cpuload-single "case=single&runs=3"
kill $(cat $S/verify/yes.pids); rm -f $S/verify/yes.pids
echo ALL_DONE

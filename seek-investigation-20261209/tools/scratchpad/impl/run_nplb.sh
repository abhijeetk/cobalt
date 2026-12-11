#!/bin/bash
# Usage: run_nplb.sh <name> <gtest_filter> [extra gtest args...]
# Installs out/tvos-arm64-simulator_qa/nplb.app on the simulator and runs it
# with --console-pty, saving all output to impl/nplb-<name>.log.
UDID=011B3A91-D628-43E8-969E-671832900A4B
BUNDLE=org.chromium.ost.chrome.unittests.dev
D=/private/tmp/claude-501/s/861199886679/scratchpad/impl
NAME=$1; FILTER=$2; shift 2
LOG=$D/nplb-$NAME.log
cd /Users/abhijeet/code/cobalt-github/src
xcrun simctl boot $UDID > /dev/null 2>&1
xcrun simctl install $UDID out/tvos-arm64-simulator_qa/nplb.app > $D/install-nplb.log 2>&1 || { echo INSTALL_FAILED; cat $D/install-nplb.log; exit 1; }
echo "filter=$FILTER args=$*" > "$LOG"
xcrun simctl launch --console-pty --terminate-running-process $UDID $BUNDLE --gtest_filter="$FILTER" "$@" >> "$LOG" 2>&1
echo "rc=$? log=$LOG"
sed 's/\x1b\[[0-9;]*m//g' "$LOG" | grep -E 'OK \]|FAILED|PASSED|Failure'; true # "$LOG" | tail -30

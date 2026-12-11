#!/bin/bash
# Usage: run_media_unittests.sh <name> <gtest_filter>
# Installs out/tvos-arm64-simulator_qa/media_unittests.app on the simulator and
# runs it with --console-pty. Note: it shares the bundle id
# org.chromium.ost.chrome.unittests.dev with nplb.app, so it replaces nplb on
# the simulator; reinstall nplb.app before running nplb again.
UDID=011B3A91-D628-43E8-969E-671832900A4B
BUNDLE=org.chromium.ost.chrome.unittests.dev
D=/private/tmp/claude-501/s/861199886679/scratchpad/issue1
NAME=$1; FILTER=$2
LOG=$D/media_unittests-$NAME.log
cd /Users/abhijeet/code/cobalt-github/src
xcrun simctl boot $UDID > /dev/null 2>&1
xcrun simctl install $UDID out/tvos-arm64-simulator_qa/media_unittests.app > $D/install-media_unittests.log 2>&1 || { echo INSTALL_FAILED; cat $D/install-media_unittests.log; exit 1; }
echo "filter=$FILTER" > "$LOG"
xcrun simctl launch --console-pty --terminate-running-process $UDID $BUNDLE --gtest_filter="$FILTER" >> "$LOG" 2>&1
echo "rc=$? log=$LOG"
sed 's/\x1b\[[0-9;]*m//g' "$LOG" | grep -E 'OK \]|FAILED|PASSED|Failure'; true

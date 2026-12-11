#!/bin/bash
# Usage: run_nplb_dev.sh <name> <gtest_filter>
# Installs out/tvos-arm64-device_qa/nplb.app on the Apple TV (same commands as
# deploy-tvos.md) and runs it with --console; log in impl-device/nplb-<name>.log.
DEV=98468415-691B-5FA2-8721-5AC9FCC31658
BUNDLE=abhijeet.tvos.org.chromium.chrome.unittests.dev
D=/private/tmp/claude-501/s/861199886679/scratchpad/impl-device
NAME=$1; FILTER=$2
LOG=$D/nplb-$NAME.log
cd /Users/abhijeet/code/cobalt-github/src
if [ "$SKIP_INSTALL" != 1 ]; then
xcrun devicectl device install app --device $DEV out/tvos-arm64-device_qa/nplb.app > $D/install-nplb-$NAME.log 2>&1 || { echo INSTALL_FAILED; tail -20 $D/install-nplb-$NAME.log; exit 1; }
fi
echo "filter=$FILTER" > "$LOG"
xcrun devicectl device process launch --device $DEV --console --terminate-existing $BUNDLE --gtest_filter="$FILTER" >> "$LOG" 2>&1
echo "rc=$? log=$LOG"
sed 's/\x1b\[[0-9;]*m//g' "$LOG" | grep -E 'OK \]|FAILED|PASSED|Failure|error' ; true

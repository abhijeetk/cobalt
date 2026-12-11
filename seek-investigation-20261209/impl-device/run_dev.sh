#!/bin/bash
# Usage: run_dev.sh <name> "<full url>" <timeout_s> [stop_pattern]
# Env: ENVJSON (optional, e.g. '{"ABH_PROBE":"tb"}').
# Launches cobalt on the Apple TV with --console (deploy-tvos.md step 4),
# stops when the pattern appears, then terminates the app.
DEV=98468415-691B-5FA2-8721-5AC9FCC31658
BUNDLE=abhijeet.tvos.org.chromium.chrome.unittests.dev
LOG=/private/tmp/claude-501/s/861199886679/scratchpad/impl-device/runs/dev-$1.log
echo "URL=$2 ENV=$ENVJSON" > "$LOG"
EXTRA=()
[ -n "$ENVJSON" ] && EXTRA=(--environment-variables "$ENVJSON")
xcrun devicectl device process launch --device $DEV --console --terminate-existing "${EXTRA[@]}" $BUNDLE "$2" >> "$LOG" 2>&1 &
PID=$!
for i in $(seq 1 $3); do sleep 1; if [ -n "$4" ] && grep -q "$4" "$LOG"; then sleep 2; break; fi; if ! kill -0 $PID 2>/dev/null; then break; fi; done
kill -INT $PID >/dev/null 2>&1; sleep 2; kill $PID >/dev/null 2>&1; wait $PID 2>/dev/null
APID=$(xcrun devicectl device info processes --device $DEV 2>/dev/null | grep -E 'cobalt.app/cobalt' | awk '{print $1}' | head -1)
[ -n "$APID" ] && xcrun devicectl device process terminate --device $DEV --pid $APID >/dev/null 2>&1
echo "log=$LOG lines=$(wc -l < "$LOG") summary=$(grep -o 'Summary:.*' "$LOG" | head -1)"

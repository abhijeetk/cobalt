#!/bin/bash
# Usage: run_url.sh <name> "<full url>" <timeout_s> [stop_pattern]
UDID=011B3A91-D628-43E8-969E-671832900A4B
BUNDLE=${BUNDLE:-dev.cobalt.tvos}
LOG=/private/tmp/claude-501/s/861199886679/scratchpad/runs/sim-$1.log
echo "URL=$2" > "$LOG"
xcrun simctl launch --console-pty --terminate-running-process $UDID $BUNDLE "$2" >> "$LOG" 2>&1 &
PID=$!
for i in $(seq 1 $3); do sleep 1; if [ -n "$4" ] && grep -q "$4" "$LOG"; then sleep 2; break; fi; done
xcrun simctl terminate $UDID $BUNDLE >/dev/null 2>&1; kill $PID >/dev/null 2>&1; wait $PID 2>/dev/null
echo "log=$LOG lines=$(wc -l < "$LOG")"

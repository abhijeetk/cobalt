#!/bin/bash
# Usage: run_sim.sh <name> "<query string>" [timeout_s]
# Launches cobalt on the simulator with the seek test page, streams the
# console to a log file, and stops when the page prints "Summary:".
UDID=011B3A91-D628-43E8-969E-671832900A4B
BUNDLE=${BUNDLE:-dev.cobalt.tvos}
NAME=$1
QS=$2
TO=${3:-240}
OUT=/private/tmp/claude-501/s/861199886679/scratchpad/runs
mkdir -p "$OUT"
LOG=$OUT/sim-$NAME.log
URL="http://127.0.0.1:8080/hls-seek-ticket-test.html?src=http://127.0.0.1:8080/streams/x36xhzz/x36xhzz.m3u8&$QS"
echo "URL=$URL" > "$LOG"
xcrun simctl launch --console-pty --terminate-running-process $UDID $BUNDLE "$URL" >> "$LOG" 2>&1 &
PID=$!
for i in $(seq 1 $TO); do
  sleep 1
  if grep -q "Summary:" "$LOG"; then sleep 2; break; fi
done
xcrun simctl terminate $UDID $BUNDLE >/dev/null 2>&1
kill $PID >/dev/null 2>&1
wait $PID 2>/dev/null
echo "log=$LOG lines=$(wc -l < "$LOG") summary=$(grep -o 'Summary:.*' "$LOG" | head -1)"

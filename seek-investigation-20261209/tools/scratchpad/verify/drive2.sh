#!/bin/bash
S=/private/tmp/claude-501/s/861199886679/scratchpad
PB=http://127.0.0.1:8090/probe.html
SRC=http://127.0.0.1:8080/streams/x36xhzz/x36xhzz.m3u8
SIMCTL_CHILD_ABH_PROBE=ctpoll $S/run_url.sh verify-ctpoll-pauseplay "$PB?case=pauseplay&src=$SRC" 60 "Summary:"
echo ALL2_DONE

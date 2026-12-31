#!/bin/bash
# Plays lines in the running test app, then prints what it logged. usage: play.sh "line" [seconds] ["line" seconds ...]
cd "$(dirname "$0")/.."; L=$(wc -l < out/last/mac.log)
while [ $# -gt 0 ]; do [ -n "$1" ] && echo "$1" >> out/last/input; sleep "${2:-0.6}"; shift 2 || shift; done
tail -n +$((L+1)) out/last/mac.log | grep -vE "${TLT_HIDE:-video|send |helper }" | cut -c1-900

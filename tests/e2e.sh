#!/bin/bash
# Starts the built Mac app against the isolated GNOME. usage: e2e.sh start [apps] [window] | stop
# Every run writes to its own folder; out/last points to the latest.
cd "$(dirname "$0")/.."; mkdir -p out
[ -f out/last/mac.pid ] && kill "$(cat out/last/mac.pid)" 2>/dev/null
[ "$1" = stop ] && exit 0
# The key of the Mac does not sign while it is locked: a channel of its own then goes through the connection of the tests.
S=(); [[ "$TLT_FLAGS" == *--channel* ]] && ioreg -n Root -d1 -a | grep -A1 CGSSessionScreenIsLocked | grep -q true && S=(--ssh "-S /tmp/tuxlight-tests-$(id -u).sock")
R=$(mktemp -d out/run-XXXXXX); ln -sfn "$(basename "$R")" out/last
nohup mac/build.noindex/Tuxlight.app/Contents/MacOS/Tuxlight --host "$(cat host)" ${TLT_FLAGS:---quiet} --open "${3:-TextEditor}" --stats "$R/stats.txt" --dump "$R" --input "$R/input" "${S[@]}" \
  --remote-command "${TLT_REMOTE:-cd ~/src/tuxlight && TLT_TIMEOUT=900 TLT_APPS='${2:-gnome-text-editor}' exec ./tests/run-headless.sh ./tests/demo.sh}" >"$R/mac.log" 2>&1 </dev/null &
echo $! > "$R/mac.pid"
for i in $(seq 32); do grep -q shown "$R/mac.log" && break; sleep 0.25; done; sleep 1.2
echo "pid $(cat "$R/mac.pid")"; grep -v "helper \|video " "$R/mac.log" | tail -25 | cut -c1-300; tail -1 "$R/stats.txt"

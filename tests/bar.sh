#!/bin/bash
# The Mac app of one GNOME program against the isolated GNOME: what its menu bar takes from the menu behind the "burger" button.
# usage: bar.sh <launcher> <command on the PC> [title to choose]...     TLT_HOST, TLT_SSH, TLT_REMOTE: another PC than usual
cd "$(dirname "$0")/.."; A=$1 C=$2; shift 2; D=$(mktemp -d out/bar-XXXXXX); : > "$D/input"
mac/build.noindex/Tuxlight.app/Contents/MacOS/Tuxlight --quiet --channel "bar$$" --app "$A" --host "${TLT_HOST:-$(cat host)}" ${TLT_SSH:+--ssh "$TLT_SSH"} --stats "$D/stats.txt" --input "$D/input" --remote-command "${TLT_REMOTE:-cd ~/src/tuxlight && TLT_TIMEOUT=60 TLT_APPS='$C' exec ./tests/run-headless.sh ./tests/demo.sh}" > "$D/mac.log" 2>&1 < /dev/null & P=$!
trap 'kill $P 2>/dev/null' EXIT
for i in $(seq 80); do grep -q "connected, extension=true" "$D/mac.log" && break; sleep .25; done; sleep 3
say() { echo "$1" >> "$D/input"; sleep "$2"; }
for i in $(seq 30); do say front .5; say bar .1; grep -q " <" "$D/mac.log" && break; done; say bar .4
for t in "$@"; do say "bar $t" 1.5; say bar .4; done
grep -E " bar |bar:|could not" "$D/mac.log" | awk '/ </{on=1} on' | cut -d' ' -f2- | cut -c1-700; echo "log: $D/mac.log"

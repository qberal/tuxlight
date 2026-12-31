#!/bin/bash
# On the PC: brutal departures of up to three Macs at once, with other draws each time; GNOME must hold. usage: crashes.sh [seed ...]
cd "$(dirname "$0")/.."; N=0
for s in "${@:-5}"; do (TLT_TIMEOUT=120 timeout 120 ./tests/run-headless.sh python3 tests/test_screen.py kill $s > out/kill-$s.txt 2>&1; echo "$s: $(grep -E '^(ok|ECHEC)|GLib.GError|virtual one stays' out/kill-$s.txt | sort | uniq -c | tr '\n' ';' | cut -c1-260)") & N=$((N+1)); [ $((N % 2)) = 0 ] && wait; done; wait

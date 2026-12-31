#!/bin/bash
# How old a picture of the desktop is when the Mac shows it (clock corrected), at the size of the window. usage: desktop-speed.sh [width height]
cd "$(dirname "$0")/.."; TLT_FLAGS="--quiet --app @bureau --channel essai" TLT_REMOTE='exec ~/src/tuxlight/tests/join.sh' tests/e2e.sh start - rien | grep -E "shown"
[ -n "$1" ] && tests/play.sh "screen $1 $2" 2 >/dev/null; tests/pc.sh 'tests/run.sh gnome-text-editor --standalone >/dev/null; sleep 2'
( for i in $(seq 100); do echo "key Bureau 12" >> out/last/input; sleep .06; done ) ; sleep 1
grep '@bureau' out/last/stats.txt | tail -6 | grep -oE '"size".*' ; kill $(cat out/last/mac.pid)
tests/pc.sh 'pkill -f "^/usr/bin/gnome-text-editor --standalone|^gnome-text-editor --standalone"; true'

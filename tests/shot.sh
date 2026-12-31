#!/bin/bash
# A window of the test app against the lasting session, on the screen of the Mac that starts at x: its picture and its numbers.
# usage: shot.sh <name> <x> [width height]
cd "$(dirname "$0")/.."; TLT_REMOTE='exec ~/src/tuxlight/tests/join.sh' tests/e2e.sh start - Edge >/dev/null
sleep 1; tests/play.sh "place Edge $2 -900" .5 "size Edge ${3:-900} ${4:-700}" 2.5 >/dev/null; mkdir -p out/shots; rm -f out/last/win-*.png
W=$(out/winshot $(cat out/last/mac.pid) out/last | grep -oE "^[0-9]+" | head -1); mv "out/last/win-$W.png" "out/shots/$1.png"; sips -g pixelWidth "out/shots/$1.png" | tail -1
grep -E "decoder|decode:" out/last/mac.log | tail -2; tests/e2e.sh stop

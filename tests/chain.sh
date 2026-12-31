#!/bin/bash
# Tuxlight itself in the background, then a program of the PC opened from it as its own Mac app, over the shared connection.
cd "$(dirname "$0")/.."; tests/e2e.sh stop
TLT_FLAGS="--background --channel essai" TLT_REMOTE='exec ~/src/tuxlight/tests/join.sh' tests/e2e.sh start - rien >/dev/null &
sleep 4.5; ls -la ~/Library/Caches/Tuxlight/; tests/play.sh "open Edge" 5
C=$(ps -axo pid,command | grep "apps.essai.noindex/Microsoft Edge.app/Contents/MacOS/Tuxlight" | grep -v grep | awk "{print \$1}"); echo "app Edge: pid $C"; ps -o command= -p $C | cut -c1-200; pgrep -P $C -fl ssh | cut -c1-110
mkdir -p out/last/shots; out/winshot $C out/last/shots | grep -E "^[0-9]"; ls out/last/shots
tests/pc.sh 'pgrep -xc tuxlight'
kill $C; kill $(cat out/last/mac.pid); sleep .5; pgrep -xl Tuxlight; ls ~/Library/Caches/Tuxlight/; wait

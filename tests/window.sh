#!/bin/bash
# Mac app: traffic lights, double click on the title bar, sizes chosen by the Mac.
cd "$(dirname "$0")/.."; export TLT_HIDE='video|send |helper|decoder|read '
tests/pc.sh 'pkill -f "^gjs tests/ask.js"; tests/run.sh gjs tests/ask.js >/dev/null; sleep .8'
TLT_REMOTE='exec ~/src/tuxlight/tests/join.sh' tests/e2e.sh start - Demandeur | grep -E "shown|title" || { echo "pas de fenetre"; exit 1; }
g() { tests/pc.sh 'tests/eval.sh "global.get_window_actors().map(a=>a.meta_window).filter(w=>/Demandeur/.test(w.title)).map(w=>{const r=w.get_frame_rect();return [r.x,r.y,r.width,r.height,w.get_maximized(),w.minimized].join(\" \")}).join()"'; }
s() { tests/play.sh "lights Demandeur $1" .3 | grep -oE "header.*"; }
echo "depart $(g)"; s a
tests/play.sh "size Demandeur 800 600" 1; echo "800x600: $(g)"; s b
tests/play.sh "dclick Demandeur 400 12" 1.3; echo "double clic: $(g)"; s c
tests/play.sh "dclick Demandeur 400 12" 1.3; echo "encore: $(g)"; s d
tests/play.sh "size Demandeur 200 100" 1; echo "trop petit: $(g)"; s e
tests/play.sh "light Demandeur min" 1.2; echo "reduite: $(g)"; tests/play.sh "open Demandeur" 1; echo "revenue: $(g)"
tests/play.sh "light Demandeur close" 1; echo "fermee: $(g)"

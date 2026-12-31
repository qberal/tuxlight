#!/bin/bash
# Mac app against ask.js (GTK 4): the three kinds of questions, answered by Mac dialogs.
cd "$(dirname "$0")/.."; export TLT_HIDE='video|send |helper|title bar|decoder|read '
tests/pc.sh 'pkill -f "^gjs tests/ask.js"; tests/run.sh gjs tests/ask.js >/dev/null; sleep .8'
TLT_REMOTE='exec ~/src/tuxlight/tests/join.sh' tests/e2e.sh start - Demandeur | grep -E "shown" || { echo "pas de fenetre"; exit 1; }
t() { tests/pc.sh 'tests/eval.sh "global.get_window_actors().map(a=>a.meta_window.title).filter(t=>/Demandeur|verrouiller/.test(t)).join()"'; }
tests/play.sh "click Demandeur 250 100" 1 "press Supprimer" .8; t
tests/play.sh "click Demandeur 250 220" 1 "press Quitter" .8; t
tests/play.sh "click Demandeur 250 340" 1 "press Déverrouiller secret42" 1; t
tests/play.sh "click Demandeur 250 100" 1 "press Annuler" .8; t

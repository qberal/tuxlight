#!/bin/bash
# Mac app against Edge: Mac shortcuts turned into Linux ones, emoji, zoom. Titles show the field, see page.html.
cd "$(dirname "$0")/.."; export TLT_HIDE='video|send |helper|title bar|decoder|read |ask|adopt|state'
[ -n "$1" ] || TLT_REMOTE='exec ~/src/tuxlight/tests/join.sh' tests/e2e.sh start - Edge | grep -E "shown" || { echo "pas de fenetre"; exit 1; }
t() { tests/pc.sh "tests/eval.sh 'global.get_window_actors().map(a=>a.meta_window.title).filter(t=>/Edge/.test(t)).join()'" | sed -E 's/ - Profil.*//;s/^\(true, .."//'; }
p() { tests/play.sh "$@"; }
p "key Edge 15 cmd" 1.5 "click Edge 250 174" .4
for k in 12 11 8 49 2 14 3; do p "key Edge $k" .05; done; sleep .3; echo "abc def     : $(t)"
p "key Edge 123 option" .1 "key Edge 7" .4; echo "Opt+gauche x: $(t)"
p "key Edge 123 cmd" .1 "key Edge 13" .4; echo "Cmd+gauche z: $(t)"
p "key Edge 124 cmd" .1 "key Edge 7" .4; echo "Cmd+droite x: $(t)"
p "key Edge 51 option" .4; echo "Opt+effacer : $(t)"
p "key Edge 51 cmd" .4; echo "Cmd+effacer : $(t)"
p "text Edge héé 🎉 ça" .5; echo "emoji       : $(t)"
p "key Edge 12 cmd" .2 "secret Edge P@s{é}[1]!\\|#€-Zz" .9; echo "mot de passe: $(t)"

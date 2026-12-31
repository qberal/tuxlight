#!/bin/bash
# Mac app showing the whole desktop of the lasting session: sizes, clicks, drags, keys, overview, reconnection, quality of the picture.
cd "$(dirname "$0")/.."; export TLT_HIDE='video|send |helper|title bar|read '
TLT_FLAGS="--quiet --app @bureau --channel essai" TLT_REMOTE='exec ~/src/tuxlight/tests/join.sh' tests/e2e.sh start - rien | grep -E "shown|desktop" || { echo "pas de bureau"; cat out/last/mac.log | tail; exit 1; }
P=$(cat out/last/mac.pid); mkdir -p out/last/shots; [ -x out/winshot ] || swiftc -O tests/winshot.swift -o out/winshot
ev() { tests/pc.sh "tests/eval.sh '$1'"; }
shot() { out/winshot $P out/last/shots >/dev/null; mv out/last/shots/win-*.png "out/last/$1.png"; }
state() { ev 'const m = Main.layoutManager.monitors.map(m=>[m.width,m.height,m.geometry_scale].join("x")).join(), f = global.display.focus_window; [m, global.get_pointer().slice(0,2).join(), Main.overview.visible, f && f.title].join(" | ")'; }
echo "depart     $(state)"; shot depart
tests/play.sh "point Bureau 300 200" .3; echo "300,200    $(state)"
tests/play.sh "screen 1000 640" 1.6; echo "1000x640   $(state)"; tests/play.sh "point Bureau 990 630" .3; echo "990,630    $(state)"; shot petit
tests/play.sh "overview" .9; echo "ensemble   $(state)"; shot ensemble; tests/play.sh "overview" .8
tests/play.sh "fits 0" 1.5; echo "ecran PC   $(state)"; tests/play.sh "point Bureau 500 320" .3; echo "milieu     $(state)"; shot ecran-pc
tests/play.sh "fits 1" 1.6; echo "adapte     $(state)"
L=$(wc -l < out/last/mac.log); pkill -P $P ssh; sleep 4; tail -n +$((L+1)) out/last/mac.log | grep -vE "video|send |helper"; echo "reconnecte $(state)"; tail -1 out/last/stats.txt | cut -c1-300
kill $P; sleep 1; echo "parti      $(state)"

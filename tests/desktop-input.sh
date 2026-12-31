#!/bin/bash
# Mac app showing the desktop of the lasting session: pointer, clicks, typing, dragging a window, Option + Tab, scrolling, how fast.
cd "$(dirname "$0")/.."; export TLT_HIDE='video|send |helper|title bar|read |tell'
TLT_FLAGS="--quiet --app @bureau --channel essai" TLT_REMOTE='exec ~/src/tuxlight/tests/join.sh' tests/e2e.sh start - rien | grep -E "shown" || { echo "pas de bureau"; exit 1; }
ev() { tests/pc.sh "tests/eval.sh '$1'"; }
at() { ev 'global.get_pointer().slice(0,2).join()'; }
wins() { ev 'global.get_window_actors().map(a=>a.meta_window).filter(w=>w.title).map(w=>{const r=w.get_frame_rect();return [w.title.slice(0,22),r.x,r.y,r.width,r.height,w.has_focus()].join(" ")}).join(" ; ")'; }
tests/play.sh "screen 1200 760" 1.6
tests/play.sh "point Bureau 300 200" .3; echo "pointeur 300,200 (x2) : $(at)"; tests/play.sh "point Bureau 1190 750" .3; echo "pointeur 1190,750 (x2): $(at)"
echo "fenetres : $(wins)"
tests/play.sh "click Bureau 250 206" .5
for k in 12 11 8 49 2 14 3; do tests/play.sh "key Bureau $k" .05; done; sleep .5; echo "frappe : $(wins)"
tests/play.sh "drag Bureau 650 46 -80 90" 1.3; echo "glisse  : $(wins)"
tests/play.sh "alttab Bureau x" 1.3; echo "Opt+Tab : $(wins)"
for i in $(seq 40); do echo "key Bureau 12" >> out/last/input; done; sleep 4.5; tail -3 out/last/stats.txt | grep -o '"frames".*'
kill $(cat out/last/mac.pid)

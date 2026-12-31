#!/bin/bash
# On the PC, in the lasting session: Teams closed (it hides in the tray), then launched again. An empty profile: nobody's account.
cd "$(dirname "$0")/.."; export $(cat out/session.env); export WAYLAND_DISPLAY=tl-test; D=$(mktemp -d /tmp/tl-teams.XXXXXX); T0=$(date +%s%N)
MINE='global.get_window_actors().map(a=>a.meta_window).filter(w=>!/Edge|gtk3|gtk4|Demandeur|diteur/.test(w.title||""))'
teams() { XDG_CONFIG_HOME=$D setsid /opt/teams-for-linux/teams-for-linux --user-data-dir=$D/p --ozone-platform=wayland "$@" >>$D/log 2>&1 </dev/null & }
w() { echo "$(( ($(date +%s%N)-T0)/1000000 )) ms $1 : $(./tests/eval.sh "$MINE.map(w=>[w.get_id(),w.get_wm_class(),w.title,w.minimized,w.get_frame_rect().width].join(' ')).join(' | ')") ; extension : $(gdbus call --session -d org.gnome.Shell -o /io/github/qberal/Tuxlight -m io.github.qberal.Tuxlight.List | grep -oE '"id":[0-9]+,"title":"[^"]*","app":"[^"]*"' | grep -i teams)"; }
up() { for i in $(seq "$1"); do ./tests/eval.sh "$MINE.length" | grep -q '"0"\|, .0.)' || return 0; sleep .3; done; return 1; }
teams; sleep 5; teams; up 30; sleep 1; w ouverte
for i in 1 2 3; do
  ./tests/eval.sh "$MINE.forEach(w=>w.delete(global.get_current_time())); 1" >/dev/null; sleep 1.5; w "fermee $i"
  teams; sleep 2.5; w "relancee $i"
done
pkill -f -- "--user-data-dir=$D/p"; sleep 1; cut -c1-160 $D/log | head -${1:-12}; case $D in /tmp/tl-teams.*) rm -rf "$D";; esac

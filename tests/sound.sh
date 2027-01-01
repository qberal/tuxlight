#!/bin/bash
# The sound of one program of the lasting session, through the network, into the Mac's player. peak should be 90, gaps should stay put.  TL_ARGS: more options for the app
cd "$(dirname "$0")/.."; tests/e2e.sh stop; D=out/sound; rm -rf $D; mkdir -p $D
A=$(tests/pc.sh 'mkdir -p out/player; tests/run.sh "python3 tests/player.py out/player 60" >/dev/null; sleep 2; export $(cat out/session.env); gdbus call --session -d org.gnome.Shell -o /io/github/qberal/Tuxlight -m io.github.qberal.Tuxlight.List' | grep -o '"title":"Joueur"[^}]*' | sed 's/.*"appId":"\([^"]*\)".*/\1/'); echo "programme : $A"
nohup mac/build.noindex/Tuxlight.app/Contents/MacOS/Tuxlight --host "$(cat host)" --quiet --app "$A" --stats $D/stats.txt ${TL_ARGS:-} --remote-command 'exec ~/src/tuxlight/tests/join.sh' >$D/mac.log 2>&1 </dev/null & P=$!
sleep "${1:-20}"; grep -i "sound\|shown" $D/mac.log; grep -o '{"sound[^}]*}' $D/stats.txt | awk 'NR%2'; kill $P
tests/pc.sh 'kill $(cat out/player/pid); tests/eval.sh "global.get_window_actors().filter(a=>a.meta_window.title==\"Joueur\").forEach(a=>a.meta_window.delete(0))" >/dev/null; rm -r out/player'

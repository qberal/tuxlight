#!/bin/bash
# Two per-program Mac apps at once, as if started from the Dock; the text editor is not running on the PC.
cd "$(dirname "$0")/.."; tests/e2e.sh stop; B=mac/build.noindex/Tuxlight.app/Contents/MacOS/Tuxlight
tests/pc.sh 'pkill -f "^/usr/bin/gnome-text-editor|^gnome-text-editor"; true'
for a in edge:microsoft-edge.desktop texte:org.gnome.TextEditor.desktop; do n=${a%%:*}; D=out/app-$n; mkdir -p $D; : > $D/input; rm -f $D/stats.txt
  nohup $B --quiet --app ${a#*:} --stats $D/stats.txt --dump $D --input $D/input --remote-command 'exec ~/src/tuxlight/tests/join.sh' >$D/mac.log 2>&1 </dev/null & P="$P $!"; done
sleep 3; for n in edge texte; do echo "== $n"; grep -vE "video|send |helper|decoder|adopt|ask|state" out/app-$n/mac.log | cut -c1-200; done
echo "rclick Edge 500 400" >> out/app-edge/input; sleep 1.2; echo cancel >> out/app-edge/input; sleep .8
echo "rclick texte 300 300" >> out/app-texte/input; sleep 1.4; echo cancel >> out/app-texte/input; sleep .8
for n in edge texte; do echo "== $n menus"; grep -E "menu shown|cancelled|popup" out/app-$n/mac.log | cut -c1-160; echo "descriptions recues : $(grep -c 'helper.*"menu":' out/app-$n/mac.log)"; done
kill $P; wait 2>/dev/null; tests/pc.sh 'tests/eval.sh "global.get_window_actors().map(a=>a.meta_window.title).join()"; sleep .5; pgrep -xc tuxlight; tests/eval.sh "new imports.gi.Gio.Settings({schema_id:\"org.gnome.desktop.wm.preferences\"}).get_string(\"button-layout\")"'

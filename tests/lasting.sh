#!/bin/bash
# On the PC: starts session.sh in the background. usage: lasting.sh [seconds] ['app;app'] [title to wait for]
cd "$(dirname "$0")/.."; pkill -TERM -f "^timeout [0-9]+ dbus-run-session" && sleep 1; rm -f out/session.env; : > out/join.log
EDGE='microsoft-edge --user-data-dir=$T/edge --no-first-run --no-default-browser-check --password-store=basic --force-renderer-accessibility=basic --ozone-platform=wayland file://$PWD/tests/PAGE.html'
# TLT_PAGE=long: a page that only scrolls.
EDGE=${EDGE/PAGE/${TLT_PAGE:-page}}
APPS=${2:-"gjs tests/scroll.js 4;gjs tests/scroll.js 3;EDGE"}
nohup ./tests/session.sh "${1:-1500}" "${APPS//EDGE/$EDGE}" >/dev/null 2>&1 </dev/null &
for i in $(seq 80); do [ -s out/session.env ] && ./tests/eval.sh "global.get_window_actors().map(a=>a.meta_window.title).join()" 2>/dev/null | grep -E "${3:-Edge}" && break; sleep .2; done
# The layout of the real PC.
./tests/eval.sh "new imports.gi.Gio.Settings({schema_id: 'org.gnome.desktop.input-sources'}).set_value('sources', new imports.gi.GLib.Variant('a(ss)', [['xkb', 'fr+mac']])); 1" >/dev/null

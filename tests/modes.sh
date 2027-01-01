#!/bin/bash
# Tuxlight itself against the lasting session: windows -> desktop -> mixed -> windows, with the real small apps, on a channel of its own.
cd "$(dirname "$0")/.."; tests/e2e.sh stop; export TLT_HIDE='video|send |helper|title bar|read |tell|clipboard'
TLT_FLAGS="--background --channel essai" TLT_REMOTE='exec ~/src/tuxlight/tests/join.sh' tests/e2e.sh start - rien >/dev/null & sleep 4.5
apps() { ps -axo pid,command | grep "essai" | grep "MacOS/Tuxlight" | grep -v grep | sed -E 's/^ *([0-9]+) .*\/([^/]*)\.app\/Contents.*Tuxlight/\1 \2/' | sed -E 's/--(remote-command|input|dump|stats|open) [^-]*//g' | cut -c1-110; }
pc() { tests/pc.sh "tests/eval.sh '[Main.layoutManager.monitors.map(m=>m.width+\"x\"+m.height).join(), global.display.focus_window?.title.slice(0,30), new imports.gi.Gio.Settings({schema_id:\"org.gnome.desktop.wm.preferences\"}).get_string(\"button-layout\")].join(\" | \")'"; }
step() { echo "== $1"; tests/play.sh "$2" "${3:-4}"; apps; pc; }
step "fenetres : ouvrir Edge" "open Edge" 5
step "bureau" "mode desktop" 5
step "hybride" "mode both" 6
tests/pc.sh 'tests/run.sh gnome-text-editor --standalone >/dev/null; sleep 2.5'; echo "== editeur ouvert sur le PC"; apps; pc
echo "== clic sur l'icone d'Edge, comme dans le Dock"; open -g -a "$HOME/Library/Caches/Tuxlight/apps.essai.noindex/Microsoft Edge.app"; sleep 1.5; apps; pc
echo "== quitter l'icone de l'editeur"; E=$(ls -d "$HOME/Library/Caches/Tuxlight/apps.essai.noindex/"*diteur*.app); swift - "$E" <<<'import AppKit; for a in NSWorkspace.shared.runningApplications where a.bundleURL?.path == CommandLine.arguments[1] { a.terminate() }'; sleep 1; tests/pc.sh 'pgrep -fc "gnome-text-editor --standalone"'; apps
step "retour aux fenetres : Edge revient" "mode windows" 6
step "bureau encore" "mode desktop" 5
echo "== le bureau se ferme"; kill $(apps | grep -E "Bureau|Desktop" | cut -d' ' -f1); sleep 1.5; apps; pc; grep "mode:" out/last/mac.log
mkdir -p out/last/shots; M=$(cat out/last/mac.pid); echo launcher >> out/last/input; sleep 1.5; out/winshot $M out/last/shots >/dev/null
for p in $(apps | cut -d' ' -f1); do kill $p; done

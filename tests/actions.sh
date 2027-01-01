#!/bin/bash
# The actions of Spotlight, from the words typed to what the PC does, in an isolated GNOME; Spotlight itself is not driven here.
cd "$(dirname "$0")/.."; ok() { if [[ "$2" =~ $3 ]]; then echo "ok    $1  ${2:0:150}"; else echo "RATE  $1 : « ${2:0:300} », pas « $3 »"; F=1; fi; }
(TL_ACTIONS=1 TL_FAST=1 mac/build.sh 2>&1 | grep error:; true); python3 tests/actions.py || F=1
D='$HOME/Tuxlight essai trouver'; tests/pc.sh "mkdir -p \"$D\"; echo essai > \"$D/zyxvut un.txt\"; ./tests/lasting.sh 100 gnome-text-editor diteur >/dev/null"
S=~/Library/Caches/Tuxlight/$(cat host).essai.ssh; ln -sfn "/tmp/tuxlight-tests-$(id -u).sock" "$S"   # the key does not sign while the Mac is locked
TLT_FLAGS="--quiet --channel essai --actions 1 --programs 1 --openers 1" TLT_REMOTE='exec ~/src/tuxlight/tests/join.sh' tests/e2e.sh start - TextEditor >/dev/null; L=out/last/mac.log
act() { local n=$(grep -c "action .* \(done\|failed\)" $L); echo "action $*" >> out/last/input; for i in $(seq 60); do [ "$(grep -c "action .* \(done\|failed\)" $L)" -gt $n ] && break; sleep .1; done; sleep "${W:-.3}"; grep -E "action |would|open:|\"launch\"|openThere" $L | grep -vE "video|input" | tail -"${K:-4}" | tr '\n' ' '; }
seen() { tests/pc.sh "for i in \$(seq 30); do tests/eval.sh 'global.get_window_actors().map(a => a.meta_window.title).join()' | grep -iE '$1' && break; sleep .2; done"; }
act app >/dev/null; act app >/dev/null
ok "programmes proposes" "$(K=2 act app)" "action app: [0-9]{2,}"
ok "une app par ses lettres" "$(act app calcul)" "Calculat"
ok "une fenetre" "$(act window edit)" "action window: 1"
ok "fichiers proposes" "$(K=2 act file)" "action file: [1-9]"
act file zyxvut >/dev/null; ok "un fichier par son nom" "$(act file zyxvut)" "Tuxlight essai trouver/zyxvut un.txt"; ok "ouvert sur le PC" "$(seen zyxvut)" "zyxvut"
echo essai > "out/zyxvut deux.txt"; act send "$PWD/out/zyxvut deux.txt" >/dev/null; ok "un fichier du Mac, ouvert sur le PC" "$(seen 'zyxvut deux')" "zyxvut deux"
ok "rien de tel" "$(K=2 act file zzqqxx rien)" "action file: 0"
ok "rapide" "$(grep -oE 'action [a-z]+: [0-9]+ in [0-9]+ ms' $L | awk '{print $(NF-1)}' | sort -n | tail -1)" "^[0-9]{1,3}$"
grep "action\|open:\|would" $L | grep -v helper | cut -c1-220
tests/e2e.sh stop; rm "$S" "out/zyxvut deux.txt"; tests/pc.sh "pkill -TERM -f '^timeout [0-9]+ dbus-run-session'; rm \"$D/zyxvut un.txt\" \"\$(xdg-user-dir DOWNLOAD)/Depuis le Mac/zyxvut deux.txt\"; rmdir \"$D\""; exit $F

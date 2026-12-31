#!/bin/bash
# The Mac apps of the programs of the PC: none before it is asked for; chosen ones go to the folder Spotlight reads, the others to the one it does not;
# one gone from the PC leaves. In scratch folders.
cd "$(dirname "$0")/.."; S=~/Library/Caches/Tuxlight/apps.essai; H=$S.noindex; F=0; export TLT_FLAGS="--quiet --channel essai --programs 1" TLT_REMOTE='exec ~/src/tuxlight/tests/join.sh'
ok() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "ECHEC $1 : « $2 » au lieu de « $3 »"; F=1; fi; }
list() { ls "$1" 2>/dev/null | tr '\n' ',' ; }
say() { echo "$1" >> out/last/input; for i in $(seq 60); do eval "$2" && break; sleep .2; done; }
D=io.github.qberal.tuxlight.essai; clean() { defaults delete $D programs 2>/dev/null; for d in $S $H; do [ -d "${d:?}" ] && find "$d" -maxdepth 1 -name '*.app' -exec rm -r {} + && rmdir "$d"; done; }
run() { tests/e2e.sh start - TextEditor >/dev/null; for i in $(seq 40); do grep -q "programs on the PC" out/last/mac.log && break; sleep .3; done; sleep 1; }
clean; run; ok "aucune app au depart" "$(list $S)$(list $H)" ""
T=org.gnome.TextEditor.desktop; C=org.gnome.Calculator.desktop
say "choose $T" '[ -n "$(list $S)" ]'; A="$S/$(ls $S)"; echo "      $A"; ok "choisie : visible" "$(ls $S | wc -l | tr -d ' ') $(list $H)" "1 "
codesign -v "$A" && [ -s "$A/Contents/Resources/icon.icns" ]; ok "signee, avec une icone" $? 0
say "choose $C" '[ $(ls $S | wc -l) = 2 ]'; ok "une deuxieme" "$(ls $S | wc -l | tr -d ' ')" 2
say "unchoose $T" '[ -n "$(list $H)" ]'; ok "retiree : rangee ailleurs" "$(ls $S | wc -l | tr -d ' ') $(list $H)" "1 $(basename "$A"),"; codesign -v "$H/$(basename "$A")"; ok "toujours signee" $? 0
say "choose $T" '[ $(ls $S | wc -l) = 2 ]'; ok "remise" "$(ls $S | wc -l | tr -d ' ')$(list $H)" 2
say "unchoose $T" '[ $(ls $S | wc -l) = 1 ]'; say "unchoose $C" '[ ! -d $S ]'; ok "plus aucune : plus de dossier" "$([ -d $S ] && echo la)" ""; ok "deux rangees" "$(ls $H | wc -l | tr -d ' ')" 2
/usr/libexec/PlistBuddy -c "Set :TuxlightApp disparu.desktop" "$H/$(basename "$A")/Contents/Info.plist"; defaults write $D programs -array-add disparu.desktop
run; ok "disparue du PC : partie ; l'autre reste" "$(ls $H | wc -l | tr -d ' ')" 1; grep -E "no longer|app for" out/last/mac.log; kill $(cat out/last/mac.pid); clean; exit $F

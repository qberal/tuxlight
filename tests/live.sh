#!/bin/bash
# The installed app on the REAL session of the PC: restarts it, then windows -> desktop -> mixed -> windows. The screen of the PC goes off
# during the desktop: only when nobody needs it. usage: live.sh [restart] [modes]     (both by default)
cd "$(dirname "$0")/.."; T=out/live; mkdir -p out/live-shots; [ $T -nt tests/live.swift ] || swiftc -O tests/live.swift -o $T || exit 1
APP="$HOME/Applications/Tuxlight.app"; LOG=~/Library/Logs/Tuxlight.log; F=0; WHAT=${*:-restart modes}
ioreg -n Root -d1 -a | grep -A1 CGSSessionScreenIsLocked | grep -q true && { echo "Mac verrouille : la cle SSH ne signerait pas, l'app ne reviendrait pas"; exit 1; }
ok() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "ECHEC $1 : « $2 » au lieu de « $3 »"; F=1; fi; }
main() { ps -axo pid,args | grep "/Applications/Tuxlight.app/Contents/MacOS/Tuxlight" | grep -v grep | awk '{print $1}'; }
small() { ps -axo pid,args | grep -E "(/Applications/Tuxlight|Tuxlight/apps.noindex)/.*\.app/Contents/MacOS/Tuxlight" | grep -v grep; }
until_() { for i in $(seq "$1"); do eval "$2" && return 0; sleep .25; done; return 1; }
mark() { L=$(($(wc -l < $LOG))); }; since() { tail -n +$((L+1)) $LOG; }
# Read only: the screens the PC shows.
screens() { ssh "$(cat host)" 'gdbus call --session -d org.gnome.Mutter.DisplayConfig -o /org/gnome/Mutter/DisplayConfig -m org.gnome.Mutter.DisplayConfig.GetCurrentState' 2>/dev/null | python3 -c "
import re,sys; t=sys.stdin.read(); l=t[t.rfind('}), ('):] if '}), (' in t else t; m=re.findall(r\"\(-?\d+, -?\d+, [\d.]+, (?:uint32 )?\d+, (?:true|false), \[\('([^']+)'\", t); print(' '.join(m) or 'aucun')"; }

case " $WHAT " in *" restart "*)
  mark; for p in $(main); do kill $p; done; until_ 60 '[ -z "$(main)" ]'; ok "fermee" "$(main)" ""; ok "fichiers retires du Finder" "$(mount | grep -c "on $HOME/$(cat host) ")" 0
  S=$(date +%s); open -g "$APP" --args --background; until_ 80 'since | grep -q "is in the Finder"'; echo "      connectee, fichiers la, en $(($(date +%s)-S)) s"
  ok "connectee" "$(since | grep -c "connected, extension=true")" 1; ok "fichiers lisibles" "$(ls ~/"$(cat host)"/Documents >/dev/null 2>&1 && echo oui)" oui;; esac

case " $WHAT " in *" modes "*)
  trap '$T mode windows' EXIT; B=$(screens); echo "      ecrans avant : $B"
  mark; $T mode desktop; until_ 60 'since | grep -q "shown"; [ -n "$(small | grep -E "Bureau|Desktop")" ]'; sleep 5; D=$(small | grep -E "Bureau|Desktop" | awk '{print $1}'); ok "bureau ouvert" "$([ -n "$D" ] && echo oui)" oui; echo "      ecrans : $(screens)"; out/winshot $D out/live-shots | grep -E '^[0-9]'
  $T mode both; sleep 7; echo "      hybride :"; small | sed -E 's/.*\/([^/]*)\.app\/Contents.*/        \1/'
  $T mode windows; until_ 60 '[ -z "$(small | grep -E "Bureau|Desktop")" ]'; sleep 3; ok "bureau ferme" "$(small | grep -cE "Bureau|Desktop")" 0; ok "ecrans du PC comme avant" "$(screens)" "$B"
  since | grep -vE "made|video" | tail -20;; esac
exit $F

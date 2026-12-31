#!/bin/bash
# The real Mac app with the lasting session: microphone (an A instead of the room), notifications (logged), files (a scratch folder).
cd "$(dirname "$0")/.."; export TLT_HIDE='video|send |helper|title bar|read |tell|ask|adopt'
R=$(tests/pc.sh 'mktemp -d /tmp/tl-share.XXXXXX'); case $R in /tmp/tl-share.*) ;; *) exit 1;; esac; tests/pc.sh "echo du PC > $R/essai.txt; printf '#!/bin/bash\nexec ~/src/tuxlight/linux/target/release/tuxlight share $R.sock $R\n' > $R.sh; chmod +x $R.sh"; A=~/Library/Caches/Tuxlight/files.essai; F=0
ok() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "ECHEC $1 : « $2 » au lieu de « $3 »"; F=1; fi; }
on() { tests/pc.sh "export \$(cat out/session.env); $1"; }
TLT_FLAGS="--quiet --channel essai --microphone tone --notes 1 --share-socket $R.sock --share $R.sh" TLT_REMOTE='export TL_MIC_LAST=1; exec ~/src/tuxlight/tests/join.sh' tests/e2e.sh start - TextEditor >/dev/null
for i in $(seq 40); do [ -e $A/essai.txt ] && break; sleep .2; done; ok "fichiers : montes par l'app" "$(cat $A/essai.txt 2>/dev/null)" "du PC"; echo "du Mac" > $A/retour.txt; ok "fichiers : ecrits" "$(tests/pc.sh "cat $R/retour.txt")" "du Mac"; mount | grep -c files.essai
on "gdbus call --session -d org.freedesktop.Notifications -o /org/freedesktop/Notifications -m org.freedesktop.Notifications.Notify Essai 0 '' 'Bonjour é' 'un <b>corps</b>' '[]' '{\"desktop-entry\": <\"org.gnome.TextEditor\">}' 5000" >/dev/null; sleep .6; ok "notification" "$(grep -c 'notification: .* | Bonjour é | un corps |' out/last/mac.log)" 1; grep "notification:" out/last/mac.log
ok "micro : ferme quand personne n'enregistre" "$(grep -c 'microphone: a program' out/last/mac.log)" 0
on 'N=$(pw-dump | grep -o "tuxlight-mic-[0-9]*" | tail -1); timeout 5 pw-record --target $N --rate 48000 --channels 1 --format s16 out/mic.raw; python3 -c "
import struct
d=open(\"out/mic.raw\",\"rb\").read(); d=d[len(d)%2+(44 if d[:4]==b\"RIFF\" else 0):]; v=struct.unpack(f\"<{len(d)//2}h\",d); i=next((i for i,x in enumerate(v) if abs(x)>500),0); v=v[i:-4800]; print(f\"{sum(a<0<=b for a,b in zip(v,v[1:]))*48000/max(1,len(v)):.1f} Hz, amplitude {max(map(abs,v),default=0)}, {len(v)/48000:.1f} s, {sum(max(map(abs,v[i:i+480]))<500 for i in range(0,len(v)-480,480))*10} ms de trous\")"; rm out/mic.raw'
sleep 6; grep microphone out/last/mac.log; ok "micro : referme ensuite" "$(grep -c 'microphone: closed' out/last/mac.log)" 1
# the PC goes away: the disk leaves, and comes back
N=$(grep -c "is in the Finder" out/last/mac.log); pkill -f "ssh .*$R.sock"; for i in $(seq 40); do mount | grep -q files.essai || break; sleep .3; done; ok "fichiers : retires pendant la coupure" "$(mount | grep -c files.essai)" 0; for i in $(seq 40); do [ "$(grep -c "is in the Finder" out/last/mac.log)" -gt $N ] && break; sleep .3; done; ok "fichiers : revenus apres une coupure" "$(cat $A/essai.txt 2>/dev/null)" "du PC"; grep "files:" out/last/mac.log
kill $(cat out/last/mac.pid); sleep 2; ok "fichiers : partis avec l'app" "$(mount | grep -c files.essai)$(ls -d $A 2>/dev/null)" 0
tests/pc.sh "rm -r ${R:?} ${R:?}.sh; ls -d ${R:?}.sock 2>/dev/null"; exit $F

#!/bin/bash
# The files of the PC on the Mac: a scratch folder of the PC, mounted here. Never the home folder. usage: share.sh [keep]
cd "$(dirname "$0")/.."; D=$(mktemp -d /tmp/tl-share.XXXXXX) || exit 1; M=$D/m; mkdir $M; F=0
R=$(tests/pc.sh 'mktemp -d /tmp/tl-share.XXXXXX'); case $R in /tmp/tl-share.*) ;; *) echo "pas de dossier sur le PC"; exit 1;; esac; RS=$R.sock
ssh -S /tmp/tuxlight-tests-$(id -u).sock -o ControlMaster=no -L "$D/s:$RS" "$(cat host)" "${TRACE:+env TL_TRACE=1} ~/src/tuxlight/linux/target/release/tuxlight share $RS $R" < <(exec sleep 1000) > $D/out 2>$D/err & P=$!
for i in $(seq 50); do grep -q ready $D/out && break; sleep .1; done
umountit() { umount $M 2>/dev/null || umount -f $M; }
end() { umountit; kill $P 2>/dev/null; pkill -P $$ sleep; tests/pc.sh "mountpoint -q ${R:?}/petit && sudo -n umount ${R:?}/petit; rm -r ${R:?}; ls -d ${RS:?} 2>/dev/null"; rm -f "${D:?}"/{s,out,err,gros,out.sql}; rmdir "${M:?}" "${D:?}"; }; trap end EXIT
mount_nfs -o "${NFSO:-vers=3,proto=ticotsord,port=$D/s,mountport=$D/s,soft,intr,locallocks,rsize=262144,wsize=262144,readahead=16,rdirplus,actimeo=2,retrycnt=0}" "<$D/s>:/essai" $M || { cat $D/err; exit 1; }
mount | grep $M; [ "${1:-}" = keep ] && { echo "$M <- $R"; read -r; cp $D/err ${TRACE:-/dev/null}; exit; }
ok() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "ECHEC $1 : « $2 » au lieu de « $3 »"; F=1; fi; }
pc() { tests/pc.sh "cd $R; $1"; }
cd $M || exit; cd - >/dev/null
echo é > "$M/été.txt"; ok "accents : ecrit en un caractere" "$(pc 'ls | xxd -p')" "c3a974c3a92e7478740a"; ok "accents : relu decompose" "$(cat "$M/$(printf 'e\xcc\x81te\xcc\x81.txt')")" é
pc 'mkdir -p "Téléchargements/Été"; echo a > "Téléchargements/Été/œuvre.txt"'; sleep 2.2; ok "dossier accentue" "$(cat "$M/Téléchargements/Été/œuvre.txt")" a
rm "$M/été.txt"; ok "effacement" "$(pc 'ls')" "Téléchargements"
ditto mac/Info.plist $M/v.plist; ok "ditto" "$?" 0; xattr -w com.apple.essai bonjour $M/v.plist; ok "attribut du Mac garde" "$(xattr -p com.apple.essai $M/v.plist)" bonjour; touch $M/.DS_Store
ok "rien d'eparpille sur le PC" "$(pc 'ls -A | tr "\n" " "')" "Téléchargements v.plist "; mv $M/v.plist $M/w.plist; ok "attribut suit le nom" "$(xattr -p com.apple.essai $M/w.plist)" bonjour; rm $M/w.plist
mkdir $M/ro; ( umask 277; echo lecture > $M/ro/f ); ok "fichier en lecture seule" "$(pc 'cat ro/f; stat -c %a ro/f' | tr '\n' ' ')" "lecture 400 "; ( echo x > $M/ro/f ) 2>/dev/null; ok "  et il le reste" $? 1
pc 'ln -s /etc/hostname dehors; ln -s '$R'/ro/f dedans; ln -s ro lien; mkfifo tuyau'; sleep 2.2; ok "lien complet vers un fichier partage" "$(cat $M/dedans)" lecture; ok "lien vers un dossier" "$(ls $M/lien)" f; ok "tuyau : n'attend pas" "$(perl -e 'alarm 3; exec @ARGV' ls -l $M/tuyau | cut -c1)" p
ln $M/ro/f $M/dur; ok "lien dur" "$(pc 'stat -c %h dur')" 2; rm -rf $M/{ro,dehors,dedans,lien,tuyau,dur,.DS_Store}; ok "tout efface" "$(pc 'ls -A')" "Téléchargements"
touch -t 202001020304.05 $M/date; ok "date" "$(pc 'TZ=Europe/Paris stat -c %y date' | cut -c1-19)" "2020-01-02 03:04:05"; chmod 751 $M/date; ok "droits" "$(pc 'stat -c %a date')" 751; rm $M/date
# many files, a real tree, both ways
mkdir $M/mille; TA=$(date +%s); python3 - "$M/mille" <<'P'
import os, sys
for i in range(300): open(f"{sys.argv[1]}/fichier-numéro-{i:05d}-avec-un-nom-assez-long.txt", "w").write(str(i))
assert len(os.listdir(sys.argv[1])) == 300; assert all(open(os.path.join(sys.argv[1], f)).read() == str(int(f.split("-")[2])) for f in os.listdir(sys.argv[1])[:200])
P
echo "      300 fichiers en $(($(date +%s)-TA)) s"; ok "300 fichiers" "$(pc 'ls mille | wc -l; cat mille/* | md5sum | cut -c1-8' | tr '\n' ' ')" "300 $(python3 -c 'import hashlib; print(hashlib.md5("".join(map(str, range(300))).encode()).hexdigest()[:8])') "
rm -r $M/mille; ok "  effaces" "$?$(pc 'ls')" "0Téléchargements"
mkdir $M/mac; cp mac/*.swift $M/mac/; cp -R linux/src tests $M/; ok "arbre copie" "$( (cd $M; find mac/*.swift src tests -type f | sort | xargs md5 -q) | md5 -q)" "$( (cd $M/..; cd "$OLDPWD"; d=$(mktemp -d); mkdir $d/mac; cp mac/*.swift $d/mac/; cp -R linux/src tests $d/; cd $d; find mac/*.swift src tests -type f | sort | xargs md5 -q | md5 -q; rm -r "${d:?}") )"
(cd $M && git init -q g && cd g && cp -R ../src . && git add -A && git -c commit.gpgsign=false -c user.name=a -c user.email=a@a commit -qm x && git status --short && git fsck 2>&1 | grep -v notice); ok "git" "$?$(pc 'cd g && git log --oneline | wc -l')" 11
sqlite3 $M/base.db "create table t(a); begin; insert into t select value from generate_series(1,20000); commit; select sum(a) from t;" > $D/out.sql 2>&1; ok "sqlite (verrous)" "$(cat $D/out.sql)$(pc 'stat -c %s base.db >/dev/null && echo la')" "200010000la"; rm -f $D/out.sql
head -c 60000000 /dev/urandom > $D/gros; A=$(md5 -q $D/gros); T0=$(perl -MTime::HiRes=time -e 'print time'); cp $D/gros $M/gros; T1=$(perl -MTime::HiRes=time -e 'print time'); ok "60 Mo vers le PC" "$(pc 'md5sum gros | cut -d" " -f1')" $A
pc 'mv gros gros2'; sleep 2.2; T2=$(perl -MTime::HiRes=time -e 'print time'); B=$(md5 -q $M/gros2); T3=$(perl -MTime::HiRes=time -e 'print time'); ok "60 Mo vers le Mac" $B $A; perl -e "printf '      %.0f Mo/s vers le PC, %.0f Mo/s vers le Mac\n', 60/($T1-$T0), 60/($T3-$T2)"; rm $D/gros
# a full disk, in the middle of a copy: a small one is needed there, so sudo without a password. Only with FULL=1: macOS 27 was seen to hang in close()
# for good after a write was refused, once in hundreds of copies; only a restart of the Mac ends that
if [ -z "${FULL:-}" ]; then echo "      disque plein : pas essaye, seulement avec FULL=1"; elif pc 'mkdir petit && sudo -n mount -t tmpfs -o size=2m,mode=777 tl-share petit' 2>/dev/null; then
  head -c 4000000 /dev/urandom > $D/gros; sleep 2.2; cp $D/gros $M/petit/f 2>/dev/null; ok "disque plein : cp le dit" $? 1; rm -f $M/petit/f
  python3 -c 'import shutil, sys; shutil.copyfile(*sys.argv[1:])' $D/gros $M/petit/f 2>/dev/null; ok "disque plein : une copie de programme le dit" $? 1; rm -f $M/petit/f
  (cd $D; COPYFILE_DISABLE=1 tar cf - gros) | tar xf - -C $M/petit 2>/dev/null; ok "disque plein : tar le dit" $? 1; rm -f $M/petit/gros
  head -c 1900000 $D/gros > $D/out.sql; cp $D/out.sql $M/petit/f; ok "  ce qui tient passe" "$?$(pc 'md5sum petit/f | cut -d" " -f1')" "0$(md5 -q $D/out.sql)"; rm -f $D/gros $D/out.sql; pc 'sudo -n umount petit'
else echo "      disque plein : pas essaye, sudo demande un mot de passe"; fi; [ -z "${FULL:-}" ] || pc 'rmdir petit'
echo un > $M/vu; pc 'echo deux > vu; echo n > nouveau'; for i in $(seq 40); do [ "$(cat $M/vu)" = deux ] && [ -e $M/nouveau ] && break; sleep .1; done; echo "      changement du PC vu en $((i*100)) ms"; ok "changement du PC vu" "$(cat $M/vu)" deux
exit $F

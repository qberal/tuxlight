#!/bin/bash
# After scrolling through a slow network, is what stays on the screen the page, to the pixel? Compared with a new connection that never hurried.
# Needs lasting.sh (TLT_PAGE=long) and net.sh. usage: sharp.sh [profile...]
cd "$(dirname "$0")/.."; S=out/winshot; [ $S -nt tests/winshot.swift ] || swiftc -O tests/winshot.swift -o $S; F=0
shoot() { rm -rf "out/sharp/$1"; mkdir -p "out/sharp/$1"; $S "$(cat out/last/mac.pid)" "out/sharp/$1" >/dev/null; mv out/sharp/$1/*.png "out/sharp/$1.png"; rmdir "out/sharp/$1"; }
start() { TLT_FLAGS="--quiet --channel essai $1" TLT_REMOTE='TL_TRACE=1 exec ~/src/tuxlight/tests/join.sh' tests/e2e.sh start - Edge >/dev/null; sleep 1; echo "size Edge 1100 760" >> out/last/input; sleep 1.5; }
near() { ffmpeg -hide_banner -i "$1" -i "$2" -lavfi "[0:v]crop=iw-40:ih-240:0:200,format=rgb24[a];[1:v]crop=iw-40:ih-240:0:200,format=rgb24[b];[a][b]psnr" -f null - 2>&1 | grep -o 'average:[0-9.a-z]*' | cut -d: -f2; }
for p in "${@:-4g}"; do
  tests/pc.sh "tests/net.sh set $p; : > out/join.log"; start "--udp $(tests/ip.sh):+1000"; echo 'point Edge 400 500' >> out/last/input; echo 'bench Edge scroll 2' >> out/last/input; sleep 1.9; shoot $p-pendant
  sleep 1.1; shoot $p-1s; sleep 3; shoot $p-apres; Q=$(tests/pc.sh 'grep -oE "[0-9]+ coarser( half)?" out/join.log | sort | uniq -c | sort -rn | head -4 | tr -s " \n" " "'); tests/e2e.sh stop; sleep .5
  start ""; shoot $p-vrai; tests/e2e.sh stop
  N=$(near out/sharp/$p-apres.png out/sharp/$p-vrai.png); echo "$p : 1 s apres l'arret $(near out/sharp/$p-1s.png out/sharp/$p-vrai.png) dB, 4 s apres $N dB  (crans : $Q)"; case $N in inf|3[7-9]*|[4-9][0-9]*) ;; *) echo "ECHEC : l'image reste abimee"; F=1;; esac
done; exit $F

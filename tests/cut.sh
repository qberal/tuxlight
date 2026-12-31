#!/bin/bash
# UDP that stops going through while SSH does, for 3 s, then for good: the picture goes on by itself, then through SSH. Needs lasting.sh and net.sh.
cd "$(dirname "$0")/.."; export TLT_HIDE='video|send |helper|title bar|read |tell|ask|adopt'; C='docker exec tl-net iptables'
tests/pc.sh 'tests/net.sh set wifi'
TLT_FLAGS="--quiet --channel essai --udp $(tests/ip.sh):+1000" TLT_REMOTE='exec ~/src/tuxlight/tests/join.sh' tests/e2e.sh start - Edge >/dev/null; echo 'point Edge 400 500' >> out/last/input; echo 'bench Edge scroll 60' >> out/last/input; sleep 2.5
seen() { grep -o '^[0-9]*\|"udp":[a-z]*\|"frames":[0-9]*' out/last/stats.txt | paste -sd' ' - | sed 's/ \([0-9]\{10\}\)/\n\1/g' | tail -"$1" | awk '{n=$3; sub(/.*:/,"",n); printf "%s%s ", ($2 ~ /true/ ? "udp " : "ssh "), n - last; last = n} END {print ""}'; }
echo "images par seconde : $(seen 2)"
for t in 3 ${1:-24}; do tests/pc.sh "$C -I FORWARD -p udp -j DROP; $C -t raw -I PREROUTING -p udp -j DROP; sleep $t; $C -D FORWARD -p udp -j DROP; $C -t raw -D PREROUTING -p udp -j DROP"; sleep 4; echo "coupe $t s : $(seen $((t + 6)))"; done
tail -1 out/last/stats.txt | cut -c1-60
grep -vE "$TLT_HIDE" out/last/mac.log | tail -n +8 | cut -c1-160; tests/e2e.sh stop; tests/pc.sh 'tests/net.sh set direct'

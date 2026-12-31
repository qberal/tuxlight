#!/bin/bash
# Clipboard between a private Mac pasteboard and the lasting session. The real one is never touched.
cd "$(dirname "$0")/.."; export TLT_HIDE='video|send |helper|title bar|read |tell|ask|adopt'; N=essai-$$; T=out/pb; [ $T -nt tests/pb.swift ] || swiftc -O tests/pb.swift -o $T
TLT_FLAGS="--quiet --pasteboard $N --channel essai" TLT_REMOTE='exec ~/src/tuxlight/tests/join.sh' tests/e2e.sh start - Edge | grep -E "shown" || { echo "pas de fenetre"; exit 1; }
on() { tests/pc.sh "export \$(cat out/session.env) WAYLAND_DISPLAY=tl-test; $1"; }
pc() { on 'timeout 3 wl-paste -n 2>/dev/null || echo "(rien)"' | head -c 200; echo; }
mark() { L=$(wc -l < out/last/mac.log); }; since() { tail -n +$((L+1)) out/last/mac.log | grep clipboard; }
mark; $T $N text "du Mac : é œ 日本 🙂"; sleep .8; since; echo "PC lit      : $(pc)"
mark; $T $N html "gras" "<b>gras</b> é"; sleep .8; since; echo "PC html     : $(on 'timeout 3 wl-paste -n -t text/html' | head -c 200)"
mark; $T $N png; sleep .8; since; echo "PC image    : $(on 'timeout 3 wl-paste -t image/png | file -')"
mark; $T $N tiff; sleep 1; since; echo "PC image    : $(on 'timeout 3 wl-paste -t image/png | file -')"
mark; $T $N secret "motdepasse"; sleep .8; since; echo "PC (secret) : $(on 'timeout 3 wl-paste -l' | tr '\n' ' ')"
mark; $T $N file /etc/hosts; sleep .8; since
mark; tests/play.sh "click Edge 250 174" .4 "key Edge 12" .3 "key Edge 12 cmd" .3 "key Edge 8 cmd" .8 >/dev/null; since; echo "Mac lit     : $($T $N read | head -c 300)"
kill $(cat out/last/mac.pid)

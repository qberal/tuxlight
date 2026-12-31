#!/bin/bash
# What a hand feels through each network of net.sh: a key to its picture, scrolling, and how long until the window is there.
# TL_UDP=off: through SSH alone. "none": straight to the PC. The lasting session has to run (lasting.sh). usage: bad.sh [title] [profile...]     TL_ARGS: more options for the app
cd "$(dirname "$0")/.."; T=${1:-Edge}; shift; mkdir -p out/bad; [ $# -eq 0 ] && set -- direct wifi 30 80 4g awful
IP=$(tests/ip.sh); A=$(mktemp -d out/bad/app-XXXX)/Tuxlight.app; cp -Rc mac/build.noindex/Tuxlight.app "$A"; trap 'rm -r "$(dirname "$A")"' EXIT   # so that building goes on
for p in "$@"; do
  V="-p 2222"; U=$IP:+1000; [ "$p" = none ] && { V="-p 22"; U=$IP:+0; } || tests/pc.sh "tests/net.sh set '$p'"; D=out/bad/${p//[^a-z0-9]/_}; rm -rf "$D"; mkdir -p "$D"; : > "$D/input"
  # The key of the Mac does not sign while it is locked: SSH through the connection of the tests, UDP alone through the bad network.
  ioreg -n Root -d1 -a | grep -A1 CGSSessionScreenIsLocked | grep -q true && V="-S /tmp/tuxlight-tests-$(id -u).sock"
  S=$(python3 -c 'import time; print(time.time())')
  $A/Contents/MacOS/Tuxlight --quiet --open "$T" --channel "bad" --stats "$D/stats.txt" --input "$D/input" --ssh "$V" --udp "${TL_UDP:-$U}" ${TL_ARGS:-} \
    --remote-command "${TL_ENV:-} exec ~/src/tuxlight/tests/join.sh" >"$D/mac.log" 2>&1 </dev/null & P=$!
  for i in $(seq 200); do grep -q "shown" "$D/mac.log" && break; sleep .1; done
  O=$(python3 -c "import time; print(round(time.time() - $S, 1))"); sleep 1.5
  echo "size $T 1100 760" >> "$D/input"; sleep 1.5
  echo "click $T 900 600" >> "$D/input"; sleep .4; echo "key $T 115" >> "$D/input"; sleep 1.5; echo "click $T 300 130" >> "$D/input"; sleep .4; echo "bench $T keys 30" >> "$D/input"; for i in $(seq 160); do grep -q "bench keys" "$D/mac.log" && break; sleep .1; done
  echo "point $T 500 500" >> "$D/input"; sleep .3; echo "bench $T scroll 4" >> "$D/input"; for i in $(seq 120); do grep -q "bench scroll" "$D/mac.log" && break; sleep .1; done
  kill $P 2>/dev/null; wait $P 2>/dev/null
  echo "== $p | first window after $O s"; grep -o "bench .*" "$D/mac.log" | sed 's/^bench /   /'
done

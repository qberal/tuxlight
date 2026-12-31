#!/bin/bash
# The title bars of programs of the PC as the Mac shows them. usage: bars.sh 'command;command' [words of a title…]
# Pictures of their top go to out/bars/. The programs run in the isolated session (lasting.sh), with settings of their own.
cd "$(dirname "$0")/.."; A=$1; shift; mkdir -p out/bars
tests/pc.sh "tests/lasting.sh 900 '$A' '$(IFS='|'; echo "$*")'" >/dev/null; sleep "${TLT_WAIT:-6}"
TLT_REMOTE='exec ~/src/tuxlight/tests/join.sh' TLT_FLAGS="--quiet $TLT_MORE" tests/e2e.sh start - "$1" >/dev/null
tests/pc.sh "tests/eval.sh \"global.get_window_actors().map(a=>a.meta_window).filter(w=>w.get_window_type()===0).map(w=>w.title).join('|')\"" | sed "s/^(true, '\"//; s/\"')$//" | tr '|' '\n' > out/bars/titles.txt; cat out/bars/titles.txt | tr '\n' '|'; echo
while read -r t; do [ -n "$t" ] && echo "open $(echo "$t" | cut -c1-40)" >> out/last/input; sleep .3; done < out/bars/titles.txt; sleep 6
rm -f out/last/win-*.png; out/winshot $(cat out/last/mac.pid) out/last >/dev/null; grep "title bar" out/last/mac.log | cut -c1-120

#!/bin/bash
# On the PC: every suite of the PC, two at a time (three GNOMEs with the lasting one, not more). Results in out/all. usage: all.sh [words of the names]
cd "$(dirname "$0")/.."; mkdir -p out/all; rm -f out/all/*
one() { local n=${1// /-} t0=$SECONDS; TLT_TIMEOUT=150 ./tests/run-headless.sh python3 tests/test_${1%% *}.py ${1#"${1%% *}"} > "out/all/$n.txt" 2>&1; echo "$1 : sortie $?, $((SECONDS - t0)) s, $(grep -cE '^ *(ok|OK)' "out/all/$n.txt") ok, $(grep -cE '^ *(RATE|FAIL|NON|KO|ECHEC)' "out/all/$n.txt") rates" >> out/all/liste.txt; }
export -f one
printf '%s\n' "host" "cursor" "drag gtk" "drag edge" "slow" "race" "first 5" "open" "clipboard" "secret" "burger" "desktop first" "desktop sizes" "desktop reopen" "desktop stress" "desktop kill" "dialog" "early" "extras" "find" "gone" "mic" "notify" "screen first" "screen stress" "pipewire" "reload" "native edge" "native gtk" "native dialogs" "native shell" | grep -E "${1:-.}" | xargs -d '\n' -P 2 -I{} bash -c 'one "{}"'
echo fini >> out/all/liste.txt

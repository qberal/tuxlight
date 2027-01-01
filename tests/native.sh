#!/bin/bash
# On the PC: the four parts of test_native.py side by side.
cd "$(dirname "$0")/.."
for p in ${1:-edge gtk dialogs shell}; do TLT_TIMEOUT=55 ./tests/run-headless.sh python3 tests/test_native.py $p > out/native-$p.txt 2>&1 & sleep 1; done; wait
for p in ${1:-edge gtk dialogs shell}; do echo "== $p"; grep -E "^(ok|ECHEC|Trace| )|Error" out/native-$p.txt | cut -c1-900; grep -vE "^\[pc\] (stream|scrolling|534)" out/native-$p.log | tail -8; done

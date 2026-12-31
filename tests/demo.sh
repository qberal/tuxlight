#!/bin/bash
# Host + sample apps, to point the Mac app at the isolated GNOME instead of the real session.
HERE=$(cd "$(dirname "$0")/.." && pwd); mkdir -p "$HERE/out"
cd "$HERE"; IFS=";"; for a in ${TLT_APPS:-gnome-text-editor}; do bash -c "exec $a" >/dev/null 2>&1 </dev/null & done
exec "$HERE/linux/target/release/tuxlight" host 2>"$HERE/out/demo.log"

#!/bin/bash
# A lasting isolated GNOME with sample apps, joined and left at will like the real one. usage: session.sh <seconds> 'app;app'
# In it: join.sh runs the host, eval.sh runs JavaScript in the shell.
cd "$(dirname "$0")/.."; mkdir -p out
TLT_TIMEOUT=$1 TLT_APPS=$2 exec ./tests/run-headless.sh bash -c 'env | grep -E "^(DBUS_SESSION_BUS_ADDRESS|XDG_RUNTIME_DIR|PIPEWIRE_RUNTIME_DIR|XDG_CONFIG_HOME|XDG_DATA_HOME|XDG_CURRENT_DESKTOP|HOME)=" > out/session.env
  IFS=";"; for a in $TLT_APPS; do bash -c "exec $a" >/dev/null 2>&1 </dev/null & done; sleep 100000'

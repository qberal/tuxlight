#!/bin/bash
# Runs "$@" next to a throwaway headless gnome-shell that shares nothing with the real session
# except the PipeWire daemon (own D-Bus, runtime dir, config, data and settings file).
set -u
prlimit --pid $$ --core=1:1   # what crashes here must not be reported in the real session: one byte is how the kernel is told to skip apport
T=$(mktemp -d /tmp/tl-test.XXXXXX); mkdir -p -m 700 "$T"/{run,config,data,cache,state}
HERE=$(cd "$(dirname "$0")/.." && pwd); mkdir -p "$T/data/gnome-shell/extensions"; cp -r "${TLT_EXT:-$HERE/linux/tuxlight@qberal.github.io}" "$T/data/gnome-shell/extensions/tuxlight@qberal.github.io"
# TLT_EXT: another version of our extension.
# TLT_NOEXT=1: without our extension, to try « tuxlight load » with the installed one.
[ -n "${TLT_NOEXT:-}" ] && rm -r "$T/data/gnome-shell/extensions/tuxlight@qberal.github.io"
# TLT_EXTRA: other extensions of this PC to load alongside (copies), space separated.
for x in ${TLT_EXTRA:-}; do for d in ~/.local/share/gnome-shell/extensions /usr/share/gnome-shell/extensions; do [ -d "$d/$x" ] && cp -r "$d/$x" "$T/data/gnome-shell/extensions/" && break; done; done; export TLT_EXTRA
export PIPEWIRE_RUNTIME_DIR=/run/user/$(id -u) XDG_RUNTIME_DIR=$T/run XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data XDG_CACHE_HOME=$T/cache XDG_STATE_HOME=$T/state GSETTINGS_BACKEND=keyfile XDG_CURRENT_DESKTOP=ubuntu:GNOME
unset DISPLAY WAYLAND_DISPLAY GNOME_SETUP_DISPLAY
mkdir -p "$T/data/Bureau"; echo "XDG_DESKTOP_DIR=\"$T/data/Bureau\"" > "$T/config/user-dirs.dirs"   # for the desktop icons extension
mkdir -p "$T/config/glib-2.0/settings"; printf "[org/gnome/desktop/wm/preferences]\nbutton-layout='%s'\n[org/gnome/desktop/interface]\ncursor-theme='Yaru'\ngtk-theme='Yaru'\nicon-theme='Yaru'\ntoolkit-accessibility=true\n" "${TLT_BUTTONS:-appmenu:close}" > "$T/config/glib-2.0/settings/keyfile"
# All of them from the start, as in a real session: enabled one after the other, some trip over each other.
[ -n "${TLT_EXTRA:-}" ] && printf "[org/gnome/shell]\nenabled-extensions=[%s'tuxlight@qberal.github.io']\n" "$(printf "'%s', " $TLT_EXTRA)" >> "$T/config/glib-2.0/settings/keyfile"
exec 3>&1; export T; timeout "${TLT_TIMEOUT:-55}" dbus-run-session -- bash -c '
  # TLT_GDB=1: under gdb, to see where the shell crashes. TLT_GDB=file: with that gdb script.
  if [ -f "${TLT_GDB:-}" ]; then G=(gdb -batch -x "$TLT_GDB" --args); elif [ -n "${TLT_GDB:-}" ]; then G=(gdb -batch -iex "set debuginfod enabled on" -ex "handle SIGPIPE SIGUSR1 SIGTERM nostop noprint pass" -ex run -ex "bt 22" -ex kill --args); else G=(); fi
  "${G[@]}" gnome-shell --headless --no-x11 --unsafe-mode --virtual-monitor 1920x1200 --wayland-display tl-test >"$T/shell.log" 2>&1 & S=$!
  export WAYLAND_DISPLAY=tl-test
  [ -n "${TLT_NOEXT:-}" ] || for i in $(seq ${TLT_GDB:+4}60); do gdbus call --session --dest org.gnome.Shell --object-path /org/gnome/Shell --method org.gnome.Shell.Extensions.EnableExtension tuxlight@qberal.github.io >/dev/null 2>&1 && break; sleep 0.1; done
  for i in $(seq ${TLT_GDB:+4}60); do gdbus call --session --dest org.gnome.Shell --object-path /org/gnome/Shell --method org.gnome.Shell.Eval "Main.layoutManager._startingUp ? 0 : (Main.overview.hide(), 1)" 2>/dev/null | grep -q "1" && break; sleep 0.1; done
  [ -n "${TLT_EXTRA:-}" ] && sleep 1 && gdbus call --session --dest org.gnome.Shell --object-path /org/gnome/Shell --method org.gnome.Shell.Eval "Main.extensionManager.getUuids().map(u => u + \" \" + Main.extensionManager.lookup(u).state).filter(t => / 1$/.test(t)).join()" >&2
  # The real PC always has a keyboard and a touchpad; give this shell permanent virtual ones.
  gdbus call --session --dest org.gnome.Shell --object-path /org/gnome/Shell --method org.gnome.Shell.Eval "const C = imports.gi.Clutter, seat = C.get_default_backend().get_default_seat(); global._tl = [C.InputDeviceType.KEYBOARD_DEVICE, C.InputDeviceType.POINTER_DEVICE].map(t => seat.create_virtual_device(t)); global._tl[1].notify_relative_motion(0, 1, 1); global._tl[0].notify_keyval(0, 0xffe1, 1); global._tl[0].notify_keyval(0, 0xffe1, 0); 1" >/dev/null
  gdbus call --session -d org.a11y.Bus -o /org/a11y/bus -m org.freedesktop.DBus.Properties.Set org.a11y.Status IsEnabled "<true>" >/dev/null 2>&1   # as on the real PC
  "$@" >&3; R=$?; kill $S 2>/dev/null; wait $S 2>/dev/null; exit $R' _ "$@" >"$T/stdout.log" 2>"$T/stderr.log"
R=$?; grep -A12 "^Traceback" "$T/stderr.log" >&2; [ -n "${TLT_EXTRA:-}" ] && { grep "^(true" "$T/stderr.log"; grep -iE "JS ERROR.*|tuxlight" "$T/shell.log" | sort | uniq -c | head -8; } >&2; [ $R -ne 0 ] && { echo "--- shell.log"; [ -n "${TLT_GDB:-}" ] && cp "$T/shell.log" /tmp/tl-shell-gdb.log; grep -A30 "received signal" "$T/shell.log" | cut -c1-260; tail -25 "$T/shell.log"; } >&2
for m in "$T"/run/doc "$T"/run/gvfs; do mountpoint -q "$m" && fusermount3 -u "$m"; done
case "$T" in /tmp/tl-test.*) for i in 1 2 3 4 5; do rm -rf --one-file-system "$T" 2>/dev/null && break; sleep 0.3; done;; esac
exit $R

#!/bin/bash
# Installs Tuxlight on this Mac. From the archive of a release nothing is built, from the sources everything is.
#   ./install.sh                   the app; it asks which PC, and installs itself there
#   ./install.sh <pc>              both sides from here: the name `ssh <pc>` knows, with a key; from the sources, needed the first time
#   ./install.sh --uninstall [pc]
set -euo pipefail
UNINSTALL=0; [ "${1:-}" = --uninstall ] && { UNINSTALL=1; shift; }
HERE=$(cd "$(dirname "$0")" && pwd)
HOST=${1:-$(cat "$HERE/host" 2>/dev/null || defaults read io.github.qberal.tuxlight host 2>/dev/null || true)}
BUILT="$HERE/Tuxlight.app"; [ -d "$BUILT" ] || BUILT=
[ -n "$HOST" ] || [ -n "$BUILT" ] || { sed -n '2,6s/^# //p' "$0"; exit 1; }
NAME="Tuxlight"; APP="$HOME/Applications/$NAME.app"
SHOWN="$HOME/Applications/$NAME"; HIDDEN="$HOME/Library/Application Support/Tuxlight/apps.noindex"   # the small apps: those Spotlight shows, the others

ours() { for p in $(pgrep -x Tuxlight); do case $(ps -o command= -p "$p") in "$HOME/Applications/"*|"$HIDDEN/"*) echo "$p";; esac; done; }
field() { [ -f "$2/Contents/Info.plist" ] && /usr/libexec/PlistBuddy -c "Print :$1" "$2/Contents/Info.plist" 2>/dev/null || true; }
# The apps made for the programs of the PC in a folder, and only those.
away() { for a in "$1"/*.app; do case $(field CFBundleIdentifier "$a") in io.github.qberal.tuxlight.app.*) rm -rf "$a";; esac; done; rmdir "$1" 2>/dev/null || true; }
# They leave by themselves: the files of the PC are taken out of the Finder first.
stop() { for p in $(ours); do kill "$p"; done; for i in $(seq 80); do [ -z "$(ours)" ] && return; sleep 0.2; done; for p in $(ours); do kill -9 "$p"; done; }

if [ $UNINSTALL = 1 ]; then
  [ -n "$HOST" ] || { echo "which PC?"; exit 1; }
  stop; "$APP/Contents/MacOS/Tuxlight" --leave --host "$HOST" || echo "$HOST does not answer: its side stays, do this again when it does"
  # -x: never into a mounted disk, which would be the files of the PC.
  rm -rfx "$APP" ~/Library/Caches/Tuxlight ~/Library/Logs/Tuxlight.log; rmdir "$HOME/$HOST" 2>/dev/null || true
  away "$SHOWN"; away "$HIDDEN"; rmdir "${HIDDEN%/*}" 2>/dev/null || true
  echo "$NAME removed"; exit
fi

[ "$(uname -m)" = arm64 ] || { echo "This Mac needs Apple silicon."; exit 1; }
if [ -z "$BUILT" ]; then
  xcrun -f swiftc >/dev/null && PATH=$HOME/.cargo/bin:$PATH command -v cargo >/dev/null || { echo "This Mac needs the Xcode command line tools (xcode-select --install) and Rust (https://rustup.rs)."; exit 1; }
  ssh -o BatchMode=yes "$HOST" 'export PATH=$HOME/.cargo/bin:$PATH; R=0
    command -v cargo >/dev/null || { echo "The PC needs Rust 1.88 or later: https://rustup.rs"; R=1; }
    for l in libpipewire-0.3 libva libva-drm libavcodec libavutil gbm egl glesv2 opus; do pkg-config --exists $l || { echo "The PC lacks $l"; R=1; }; done
    [ $R = 0 ] || echo "On Ubuntu or Debian: apt install build-essential pkg-config libclang-dev libpipewire-0.3-dev libva-dev libavcodec-dev libavutil-dev libgbm-dev libegl-dev libgles-dev libopus-dev"
    exit $R' || exit 1
  echo "$HOST" > "$HERE/host"   # for the tests
  # The PC builds its own side, which then travels in the app like that of a release.
  ssh "$HOST" "mkdir -p ~/src/tuxlight/{linux,net}"; mkdir -p "$HERE/out/pc"
  scp -q -r "$HERE"/net/{Cargo.toml,Cargo.lock,src} "$HOST:src/tuxlight/net/"
  scp -q -r "$HERE"/linux/{Cargo.toml,Cargo.lock,build.rs,wrapper.h,src} "$HOST:src/tuxlight/linux/"
  ssh "$HOST" 'cd ~/src/tuxlight/linux && PATH=$HOME/.cargo/bin:$PATH cargo build --release --locked -q && strip -o target/release/tuxlight.small target/release/tuxlight'
  scp -q "$HOST:src/tuxlight/linux/target/release/tuxlight.small" "$HERE/out/pc/tuxlight"
  "$HERE/mac/build.sh" >/dev/null; BUILT="$HERE/mac/build.noindex/Tuxlight.app"
fi
[ -z "$HOST" ] || { echo "== Linux ($HOST)"; "$BUILT/Contents/MacOS/Tuxlight" --install "$HOST"; }
echo "== Mac"
# The programs whose app is running now: it comes back behind the other windows, with the new version. An app may have changed folder since it started.
OPEN=$(for p in $(ours); do n=$(ps -o command= -p "$p" | sed -E 's|^(.*\.app)/Contents/MacOS/.*|\1|'); for d in "$SHOWN" "$HIDDEN"; do field TuxlightApp "$d/${n##*/}"; done; done | sort -u | grep -v '^@' | paste -sd '|' - || true)
stop
mkdir -p ~/Applications; rm -rf "$APP"; cp -R "$BUILT" "$APP"
if [ -n "$HOST" ]; then "$APP/Contents/MacOS/Tuxlight" --at-login; open -g "$APP" --args --background ${OPEN:+--reopen "$OPEN"}; else open "$APP"; fi   # without a PC: the welcome
echo "$APP"

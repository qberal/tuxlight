#!/bin/bash
# Installs Tuxlight on this Mac and on the Linux PC. From the archive of a release nothing is built, from the sources everything is.
#   ./install.sh <pc>              the name `ssh <pc>` knows, with a key (no password asked); only needed the first time
#   ./install.sh --uninstall [pc]
set -euo pipefail
UNINSTALL=0; [ "${1:-}" = --uninstall ] && { UNINSTALL=1; shift; }
HERE=$(cd "$(dirname "$0")" && pwd)
HOST=${1:-$(cat "$HERE/host" 2>/dev/null || defaults read io.github.qberal.tuxlight host 2>/dev/null || true)}
BUILT="$HERE/Tuxlight.app"; [ -d "$BUILT" ] || BUILT=
[ -n "$HOST" ] || { sed -n '2,5s/^# //p' "$0"; exit 1; }
NAME="Tuxlight"; APP="$HOME/Applications/$NAME.app"
SHOWN="$HOME/Applications/$NAME"; HIDDEN="$HOME/Library/Application Support/Tuxlight/apps.noindex"   # the small apps: those Spotlight shows, the others
EXT='~/.local/share/gnome-shell/extensions/tuxlight@qberal.github.io'

ours() { for p in $(pgrep -x Tuxlight); do case $(ps -o command= -p "$p") in "$HOME/Applications/"*|"$HIDDEN/"*) echo "$p";; esac; done; }
field() { [ -f "$2/Contents/Info.plist" ] && /usr/libexec/PlistBuddy -c "Print :$1" "$2/Contents/Info.plist" 2>/dev/null || true; }
# The apps made for the programs of the PC in a folder, and only those.
away() { for a in "$1"/*.app; do case $(field CFBundleIdentifier "$a") in io.github.qberal.tuxlight.app.*) rm -rf "$a";; esac; done; rmdir "$1" 2>/dev/null || true; }
# They leave by themselves: the files of the PC are taken out of the Finder first.
stop() { for p in $(ours); do kill "$p"; done; for i in $(seq 80); do [ -z "$(ours)" ] && return; sleep 0.2; done; for p in $(ours); do kill -9 "$p"; done; }

if [ $UNINSTALL = 1 ]; then
  stop; "$APP/Contents/MacOS/Tuxlight" --not-at-login || true
  ssh "$HOST" "~/.local/bin/tuxlight extension off; ~/.local/bin/tuxlight launchers remove; rm -f ~/.local/share/applications/tuxlight-open.desktop; grep -qs '^# Tuxlight' ~/.config/ubuntu-mimeapps.list && rm ~/.config/ubuntu-mimeapps.list; rm -rf $EXT ~/.local/bin/tuxlight ~/.local/share/tuxlight; systemctl --user set-property --runtime org.gnome.Shell@wayland.service MemorySwapMax=infinity 2>/dev/null; for u in pipewire pipewire-pulse wireplumber; do systemctl --user set-property --runtime \$u.service MemorySwapMax=infinity; done 2>/dev/null; true" \
    || echo "$HOST does not answer: its side stays, do this again when it does"
  # -x: never into a mounted disk, which would be the files of the PC.
  rm -rfx "$APP" ~/Library/Caches/Tuxlight ~/Library/Logs/Tuxlight.log; rmdir "$HOME/$HOST" 2>/dev/null || true
  defaults delete io.github.qberal.tuxlight programs 2>/dev/null || true
  away "$SHOWN"; away "$HIDDEN"; rmdir "${HIDDEN%/*}" 2>/dev/null || true
  echo "$NAME removed"; exit
fi

if [ -n "$BUILT" ]; then
[ "$(uname -m)" = arm64 ] || { echo "This Mac needs Apple silicon."; exit 1; }
ssh -o BatchMode=yes "$HOST" 'mkdir -p ~/.local/bin; cat > ~/.local/bin/tuxlight.new; chmod 755 ~/.local/bin/tuxlight.new
  [ "$(uname -m)" = x86_64 ] || { echo "The PC is not an x86_64: build from the sources."; rm ~/.local/bin/tuxlight.new; exit 1; }
  L=$(ldd ~/.local/bin/tuxlight.new 2>&1 | grep "not found") || exit 0
  echo "$L"; rm ~/.local/bin/tuxlight.new
  echo "On Ubuntu 24.04: sudo apt install libpipewire-0.3-0t64 libavcodec60 libva2 libva-drm2 libgbm1 libegl1 libgles2 libopus0"
  echo "Elsewhere: build from the sources, https://github.com/qberal/tuxlight"; exit 1' < "$HERE/pc/tuxlight" || exit 1
else
[ "$(uname -m)" = arm64 ] && xcrun -f swiftc >/dev/null && PATH=$HOME/.cargo/bin:$PATH command -v cargo >/dev/null || { echo "This Mac needs Apple silicon, the Xcode command line tools (xcode-select --install) and Rust (https://rustup.rs)."; exit 1; }
ssh -o BatchMode=yes "$HOST" 'export PATH=$HOME/.cargo/bin:$PATH; R=0
  command -v cargo >/dev/null || { echo "The PC needs Rust 1.88 or later: https://rustup.rs"; R=1; }
  for l in libpipewire-0.3 libva libva-drm libavcodec libavutil gbm egl glesv2 opus; do pkg-config --exists $l || { echo "The PC lacks $l"; R=1; }; done
  [ $R = 0 ] || echo "On Ubuntu or Debian: apt install build-essential pkg-config libclang-dev libpipewire-0.3-dev libva-dev libavcodec-dev libavutil-dev libgbm-dev libegl-dev libgles-dev libopus-dev"
  exit $R' || exit 1
echo "$HOST" > "$HERE/host"   # for build.sh
fi
defaults write io.github.qberal.tuxlight host "$HOST"
(
  echo "== Linux ($HOST)"
  if [ -n "$BUILT" ]; then
    ssh "$HOST" "mkdir -p $EXT"
    scp -q "$HERE"/pc/tuxlight@qberal.github.io/* "$HOST:.local/share/gnome-shell/extensions/tuxlight@qberal.github.io/"
    ssh "$HOST" 'mv ~/.local/bin/tuxlight.new ~/.local/bin/tuxlight'
  else
  ssh "$HOST" "mkdir -p ~/src/tuxlight/{linux,net} ~/.local/bin $EXT"
  scp -q -r "$HERE"/net/{Cargo.toml,Cargo.lock,src} "$HOST:src/tuxlight/net/"
  scp -q -r "$HERE"/linux/{Cargo.toml,Cargo.lock,build.rs,wrapper.h,src} "$HOST:src/tuxlight/linux/"
  scp -q "$HERE"/linux/tuxlight@qberal.github.io/* "$HOST:.local/share/gnome-shell/extensions/tuxlight@qberal.github.io/"
  ssh "$HOST" 'cd ~/src/tuxlight/linux && PATH=$HOME/.cargo/bin:$PATH cargo build --release --locked -q && install -m755 target/release/tuxlight ~/.local/bin/'
  fi
  ssh "$HOST" '~/.local/bin/tuxlight launchers add && ~/.local/bin/tuxlight extension on
    # A pause at the keyboard of the PC is enough for GNOME to take the extension, or its new version.
    ~/.local/bin/tuxlight load || echo "the GNOME extension will be up to date at the next login on the PC"'
) & LINUX=$!
[ -n "$BUILT" ] || { "$HERE/mac/build.sh" >/dev/null; BUILT="$HERE/mac/build.noindex/Tuxlight.app"; }
wait $LINUX
echo "== Mac"
# The programs whose app is running now: it comes back behind the other windows, with the new version. An app may have changed folder since it started.
OPEN=$(for p in $(ours); do n=$(ps -o command= -p "$p" | sed -E 's|^(.*\.app)/Contents/MacOS/.*|\1|'); for d in "$SHOWN" "$HIDDEN"; do field TuxlightApp "$d/${n##*/}"; done; done | sort -u | grep -v '^@' | paste -sd '|' - || true)
stop
mkdir -p ~/Applications; rm -rf "$APP"; cp -R "$BUILT" "$APP"
"$APP/Contents/MacOS/Tuxlight" --at-login
open -g "$APP" --args --background ${OPEN:+--reopen "$OPEN"}
echo "$APP"

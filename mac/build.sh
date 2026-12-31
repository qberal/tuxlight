#!/bin/bash
# Builds mac/build.noindex/Tuxlight.app; Spotlight does not read a folder with this name
set -euo pipefail
cd "$(dirname "$0")"; A=build.noindex/Tuxlight.app
mkdir -p $A/Contents/{MacOS,Resources}; cp Info.plist $A/Contents/
# The version changes with the sources, so the apps made from an older one are remade.
[ -s ../host ] && /usr/libexec/PlistBuddy -c "Add :TuxlightHost string $(cat ../host)" $A/Contents/Info.plist   # install.sh wrote it
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(cat *.swift net.h ../net/src/*.rs ../net/Cargo.toml Info.plist | cksum | cut -d' ' -f1)" $A/Contents/Info.plist
(cd ../net && PATH=$HOME/.cargo/bin:$PATH MACOSX_DEPLOYMENT_TARGET=15.0 cargo build --release -q)
swiftc $([ -n "${TL_FAST:-}" ] && echo -Onone -j8 || echo -O -wmo) -swift-version 5 -target arm64-apple-macos15.0 -import-objc-header net.h -Xlinker ../net/target/release/libtuxlight_net.a -Xlinker -dead_strip \
  -o $A/Contents/MacOS/Tuxlight [A-Z]*.swift main.swift
$A/Contents/MacOS/Tuxlight --write-icon $A/Contents/Resources/icon.icns
codesign --force --sign - --identifier io.github.qberal.tuxlight $A 2>/dev/null
echo "$PWD/$A"

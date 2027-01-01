#!/bin/bash
# Builds mac/build.noindex/Tuxlight.app; Spotlight does not read a folder with this name
set -euo pipefail
cd "$(dirname "$0")"; A=build.noindex/Tuxlight.app
mkdir -p $A/Contents/{MacOS,Resources/pc}; cp Info.plist $A/Contents/; cp -R icon/Assets.car icon/Tuxlight.icns en.lproj fr.lproj $A/Contents/Resources/   # icon/make.sh makes them
# The part for the PC travels in the app, which installs it: ../out/pc/tuxlight comes from install.sh or release.sh.
cp ../linux/tuxlight@qberal.github.io/{extension.js,metadata.json} $A/Contents/Resources/pc/; [ ! -f ../out/pc/tuxlight ] || cp ../out/pc/tuxlight $A/Contents/Resources/pc/
# The version changes with the sources, so the apps made from an older one are remade.
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(cat *.swift net.h ../net/src/*.rs ../net/Cargo.toml Info.plist *.lproj/* | cksum | cut -d' ' -f1)" $A/Contents/Info.plist
(cd ../net && PATH=$HOME/.cargo/bin:$PATH MACOSX_DEPLOYMENT_TARGET=15.0 cargo build --release -q)
T=$(mktemp -d); trap 'rm -r "$T"' EXIT; X=$(dirname "$(dirname "$(dirname "$(xcrun --find swiftc)")")")
echo '["AppIntent","AppEntity","AppEnum","EntityQuery","DynamicOptionsProvider","AppShortcutsProvider","AppIntentsPackage","AnyResolverProviding","Resolver"]' > "$T/protocols.json"
swiftc $([ -n "${TL_FAST:-}" ] && echo -Onone -num-threads 8 || echo -O) -wmo -module-name Tuxlight -swift-version 5 -target arm64-apple-macos15.0 -import-objc-header net.h -Xlinker ../net/target/release/libtuxlight_net.a -Xlinker -dead_strip \
  -emit-const-values-path "$T/values.swiftconstvalues" -Xfrontend -const-gather-protocols-file -Xfrontend "$T/protocols.json" \
  -o $A/Contents/MacOS/Tuxlight [A-Z]*.swift main.swift
# macOS only runs the actions of Spotlight and Shortcuts for an app that a team of Apple signed; the free one of any Apple account will do.
# Without a certificate the app is the same, minus these actions. TL_SIGN=-: never, for a release, since a certificate carries a name.
S=${TL_SIGN:-$(security find-identity -v -p codesigning | sed -n 's/^.*"\(\(Apple Development\|Developer ID Application\): .*\)"$/\1/p' | head -1)}; S=${S:--}
# Their description is made as Xcode does, with its tool: the Command Line Tools alone do not have it. TL_ACTIONS=1: for the tests.
rm -rf $A/Contents/Resources/Metadata.appintents
if [ "$S" != - ] || [ -n "${TL_ACTIONS:-}" ] && P=$(xcrun --find appintentsmetadataprocessor 2>/dev/null); then
  echo "$PWD/Actions.swift" > "$T/sources"; echo "$T/values.swiftconstvalues" > "$T/values"
  "$P" --output $A/Contents/Resources --toolchain-dir "$X" --module-name Tuxlight --sdk-root "$(xcrun --show-sdk-path)" --xcode-version "$(xcodebuild -version | sed -n 's/^Build version //p')" \
    --platform-family macOS --deployment-target 15.0 --target-triple arm64-apple-macos15.0 --source-file-list "$T/sources" --swift-const-vals-list "$T/values" --force --quiet-warnings > "$T/log" 2>&1 || cat "$T/log"
fi
rm -f $A/Contents/Resources/icon.icns
codesign --force --sign "$S" --identifier io.github.qberal.tuxlight $A 2>/dev/null || { S=-; rm -rf $A/Contents/Resources/Metadata.appintents; codesign --force --sign - --identifier io.github.qberal.tuxlight $A; }   # a keychain that stays closed
touch $A   # macOS looks at the icon again
echo "$PWD/$A"

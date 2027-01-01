#!/bin/bash
# Tuxlight.icon (Icon Composer) -> Assets.car for macOS 26 and later, Tuxlight.icns before. Needs Xcode, so the result is kept in git.
set -euo pipefail; cd "$(dirname "$0")"; T=$(mktemp -d)
xcrun actool Tuxlight.icon --compile "$T" --platform macosx --minimum-deployment-target 15.0 --app-icon Tuxlight --output-partial-info-plist "$T/i.plist" >/dev/null
cp "$T/Assets.car" "$T/Tuxlight.icns" .; rm -r "$T"

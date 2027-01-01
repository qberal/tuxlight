#!/bin/bash
# What a Mac leaves beside files on a disk that cannot hold it (._name), dragged out of a window of the PC. Needs no PC: the Fetch of the app,
# with a script in the place of ssh that hands it archives made here. No window; its own folder for the settings and the cache.
cd "$(dirname "$0")/.."; D=$(mktemp -d /tmp/tl-dots.XXXXXX) || exit 1; trap 'chmod -R u+w "${D:?}"; rm -r "$D"' EXIT; mkdir $D/{src,tars,home}
printf '#!/bin/bash\nread -r l; l=${l#??}; exec cat "%s/tars/${l%%%%\\\\*}.tar"\n' $D > $D/ssh; chmod +x $D/ssh   # ["name\/..."] -> name.tar
for f in mac/[A-Z]*.swift; do sed "s#/usr/bin/ssh#$D/ssh#g" $f > $D/src/$(basename $f); done
cat > $D/src/main.swift <<'S'
import AppKit
guard Fetch.folder.path.hasPrefix(option("--in")!) else { print("not in its own folder: \(Fetch.folder.path)"); exit(2) }
var paths = try! String(contentsOfFile: option("--list")!, encoding: .utf8).split(separator: "\n").map(String.init)
func next() {
    guard !paths.isEmpty else { exit(0) }
    let p = paths.removeFirst(); Fetch([p], size: nil).then { print("\(p)\t\($0?.first?.path ?? "")"); next() }
}
next(); RunLoop.main.run()
S
(cd net && PATH=$HOME/.cargo/bin:$PATH MACOSX_DEPLOYMENT_TARGET=15.0 cargo build --release -q) || exit 1
swiftc -Onone -j4 -swift-version 5 -target arm64-apple-macos15.0 -import-objc-header mac/net.h -Xlinker net/target/release/libtuxlight_net.a -o $D/dots $D/src/*.swift 2>&1 | grep error:
python3 -I tests/dots.py make $D && CFFIXED_USER_HOME=$D/home $D/dots --host nobody --channel dots --quiet --in $D --list $D/list > $D/said 2> $D/log; python3 -I tests/dots.py check $D; r=$?
[ $r = 0 ] || grep -v 'from the PC in' $D/log | sort | uniq -c | sort -rn | head -5; exit $r

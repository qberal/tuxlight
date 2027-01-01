#!/bin/bash
# Every text of the Mac app exists in every language, with the same values in it, and none is left over. The compiler says which texts there are.
cd "$(dirname "$0")/../mac"; T=$(mktemp -d); M=$PWD
(cd "$T" && swiftc -c -Onone -j8 -swift-version 5 -target arm64-apple-macos15.0 -import-objc-header "$M/net.h" -suppress-warnings -emit-localized-strings -emit-localized-strings-path "$T" "$M"/[A-Z]*.swift "$M/main.swift") || exit 1
python3 - "$T" *.lproj <<'PY'
import glob, json, plistlib, re, subprocess, sys
here = {k["key"] for f in glob.glob(sys.argv[1] + "/*.stringsdata") for k in json.load(open(f))["tables"].get("Localizable", [])}
here -= {"…", "%lld ms", "192.168.1.20", "Version %@", "%@", "~/%@", "github.com/qberal/tuxlight"}   # the same everywhere
values = lambda s: sorted(re.sub(r"\d+\$", "", v) for v in re.findall(r"%(?:\d+\$)?(?:lld|lf|d|@)", s))
bad = 0 if len(here) > 250 else 1
print(len(here), "texts")
for l in sys.argv[2:]:
    t = plistlib.loads(subprocess.check_output(["plutil", "-convert", "xml1", "-o", "-", l + "/Localizable.strings"]))
    if l != "en.lproj":
        for k in sorted(here - t.keys()): bad += 1; print(l, "lacks:", k)
    for k in sorted(k for k in t.keys() - here if "${" not in k): bad += 1; print(l, "has for nothing:", k)
    for k, v in t.items():
        if values(k) != values(v): bad += 1; print(l, "other values:", k, "->", v)
print("ok" if not bad else f"{bad} to fix"); sys.exit(bad > 0)
PY
R=$?; rm -r "$T"; exit $R

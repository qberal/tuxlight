#!/bin/bash
# Makes the archive of a release out of the last commit: the Mac app, the program of the PC built in a bare Ubuntu 24.04, install.sh.
# Needs Docker, which may run x86_64. usage: ./release.sh     then: gh release create v… out/release/tuxlight.tar.gz*
set -euo pipefail
cd "$(dirname "$0")"; [ -z "$(git status --porcelain)" ] || { echo "commit first"; exit 1; }
V=$(sed -n 's/^version = "\(.*\)"/\1/p' linux/Cargo.toml); O=$PWD/out/release; T=$(mktemp -d /tmp/tuxlight-release.XXXXXX); A=$T/tuxlight; mkdir -p "$O" "$T/src" "$A" "$T/pc"
git archive HEAD | tar x -C "$T/src"      # never the file `host` nor anything else of this folder
export PATH=$HOME/.cargo/bin:$PATH

# The licences of what is compiled in, taken from the packages themselves.
cat > "$T/licences.py" <<'PY'
import json, os, subprocess, sys
seen = {}
for d, target in ((a, t) for a, t in zip(sys.argv[1::2], sys.argv[2::2])):
    m = json.loads(subprocess.check_output(["cargo", "metadata", "--locked", "--format-version", "1", "--filter-platform", target, "--manifest-path", d + "/Cargo.toml"]))
    nodes = {n["id"]: n for n in m["resolve"]["nodes"]}; todo, ids = [m["resolve"]["root"]], set()
    while todo:
        i = todo.pop()
        if i in ids: continue
        ids.add(i); todo += [x["pkg"] for x in nodes[i]["deps"] if any(k["kind"] is None for k in x["dep_kinds"])]
    for p in m["packages"]:
        if p["id"] in ids and p["source"]: seen[(p["name"], p["version"])] = p
print("Tuxlight is under the MIT licence (LICENSE). Its programs contain these packages:\n")
missing = []
for (n, v), p in sorted(seen.items()):
    folder = os.path.dirname(p["manifest_path"]); print("=" * 100 + f"\n{n} {v}   {p['license']}   {p['repository'] or ''}\n")
    files = [f for f in sorted(os.listdir(folder)) if f.upper().startswith(("LICENSE", "LICENCE", "COPYING", "NOTICE", "UNLICENSE", "COPYRIGHT")) and os.path.isfile(folder + "/" + f)]
    if not files: missing.append(n); print("(no licence file in the package; authors: " + ", ".join(p["authors"]) + ")\n")
    for f in files: print(open(folder + "/" + f, errors="replace").read().strip() + "\n")
print(len(seen), "packages; without a file:", missing, file=sys.stderr)
PY
python3 "$T/licences.py" "$T/src/linux" x86_64-unknown-linux-gnu "$T/src/net" aarch64-apple-darwin > "$A/LICENSES-packages.txt"

docker run --rm --platform linux/amd64 --cpus 8 -v "$T/src:/src:ro" -v "$T/pc:/out" -v tuxlight-release:/root ubuntu:24.04 bash -euc '
  export DEBIAN_FRONTEND=noninteractive; apt-get update -qq; apt-get install -qq -y curl ca-certificates build-essential pkg-config libclang-dev libpipewire-0.3-dev libva-dev libavcodec-dev libavutil-dev libgbm-dev libegl-dev libgles-dev libopus-dev >/dev/null
  export PATH=/root/.cargo/bin:$PATH; command -v cargo >/dev/null || curl -sSf https://sh.rustup.rs | sh -s -- -y -q --profile minimal
  cp -r /src /build; cd /build/linux; CARGO_TARGET_DIR=/root/target RUSTFLAGS="--remap-path-prefix=/root/.cargo/registry/src= -Cstrip=symbols" cargo build --release --locked -q
  install -m755 /root/target/release/tuxlight /out/' &
# The addresses of files of this Mac do not leave with the app.
(cd "$T/src" && RUSTFLAGS="--remap-path-prefix=$HOME/.cargo/registry/src= --remap-path-prefix=$T/src=" CFLAGS="-ffile-prefix-map=$HOME/.cargo/registry/src=" TL_SIGN=- mac/build.sh >/dev/null)
B=$T/src/mac/build.noindex/Tuxlight.app; wait $!
cp "$T/pc/tuxlight" "$B/Contents/Resources/pc/"; cp "$A/LICENSES-packages.txt" "$T/src/LICENSE" "$B/Contents/Resources/"   # the app alone is enough
strip -S -x "$B/Contents/MacOS/Tuxlight" 2>/dev/null; codesign --force --sign - --identifier io.github.qberal.tuxlight "$B"
cp -R "$B" "$A/"; cp "$T/src/"{install.sh,LICENSE,README.md} "$A/"

# Nothing of this Mac in what leaves.
if LC_ALL=C grep -rlaF -e "$HOME" -e "/Users/" -e "$T" "$A"; then echo "private paths in the files above"; exit 1; fi
[ ! -s host ] || ! LC_ALL=C grep -rlaF -e "$(cat host)" "$A" || { echo "the name of your PC is in the files above"; exit 1; }
codesign --verify --strict "$A/Tuxlight.app"
COPYFILE_DISABLE=1 tar --no-xattrs --no-mac-metadata --uid 0 --gid 0 --uname root --gname root -C "$T" -czf "$O/tuxlight.tar.gz" tuxlight
(cd "$O" && shasum -a 256 tuxlight.tar.gz | tee tuxlight.tar.gz.sha256); echo "v$V: $O/tuxlight.tar.gz ($(du -h "$O/tuxlight.tar.gz" | cut -f1 | tr -d ' '))"; rm -r "$T"

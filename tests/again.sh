#!/bin/bash
# The Mac's player with a clock and an output of its own: no PC, no sound. The output stopped, because the connection was lost or the sound turned off, and sound
# is there again sooner or later: it has to be heard at once.
set -euo pipefail; cd "$(dirname "$0")/.."; D=$(mktemp -d); trap 'rm -r "$D"' EXIT
perl -0pe 's/ProcessInfo\.processInfo\.systemUptime/clock/g; s/DispatchQueue\.main\.async \{/later {/g; s/private func start\(\) \{.*?\n    \}\n/private func start() { engine = AVAudioEngine() }\n    var runs: Bool { engine != nil }\n/s; s/private func render/func render/' mac/Sound.swift > "$D/Sound.swift"
cat > "$D/main.swift" <<'S'
import AVFoundation
var clock = 1000.0
func later(_ f: () -> Void) { f() }
func log(_ s: String) {}
extension Data { func get<T>(_ at: Int, as: T.Type) -> T { withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: T.self) } } }
final class OpusReader { let lost = 0; func read(_ d: Data, _ use: (AVAudioPCMBuffer) -> Void) {} }
/// Plays for 5 s, stops, plays again `after` seconds. Milliseconds until something is heard again, nil if nothing is within 20 s.
func again(after: Double) -> Int? {
    let p = SoundPlayer(), l = UnsafeMutablePointer<Float>.allocate(capacity: 480), r = UnsafeMutablePointer<Float>.allocate(capacity: 480)
    var d = Data(count: 8); for _ in 0..<960 { withUnsafeBytes(of: Int16(9000).littleEndian) { d.append(contentsOf: $0) } }
    var k = 0
    /// 10 ms
    func step(_ plays: Bool) -> Bool { clock += 0.01; k += 1; if plays { p.push(d) }; if k % 100 == 0 { p.tick() }; return p.runs && p.render(l, r, 480) && l[479] > 0.1 }
    for _ in 0..<500 { _ = step(true) }
    p.stop()
    for _ in 0..<Int(after * 100) { if step(false) { return -1 } }
    for i in 1...2000 { if step(true) { return i * 10 } }
    return nil
}
var bad = 0
for a in [0, 0.1, 0.5, 0.9, 0.98, 1.2, 5] { let t = again(after: a), ok = t.map { (0...200).contains($0) } ?? false; print(ok ? "ok   " : "ECHEC", "le son revient \(a) s apres l'arret :", t.map { "\($0) ms" } ?? "muet"); if !ok { bad += 1 } }
exit(bad == 0 ? 0 : 1)
S
swiftc -O -swift-version 5 -target arm64-apple-macos15.0 -o "$D/again" "$D/Sound.swift" "$D/main.swift"; "$D/again"

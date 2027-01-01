#!/bin/bash
# The Mac's player with a clock, a decoder and an output of its own: no PC, no sound. Each sample is the time at which the PC played it.
# A program that stops playing for a moment now and then is heard as soon as one that goes on; a network that holds everything back still gets its reserve.
set -euo pipefail; cd "$(dirname "$0")/.."; D=$(mktemp -d); trap 'rm -r "$D"' EXIT
perl -0pe 's/ProcessInfo\.processInfo\.systemUptime/clock/g; s/DispatchQueue\.main\.async \{/later {/g; s/private func start\(\) \{.*?\n    \}\n/private func start() { engine = AVAudioEngine() }\n/s; s/private func render/func render/' mac/Sound.swift > "$D/Sound.swift"
cat > "$D/main.swift" <<'S'
import AVFoundation
var clock = 1000.0
func later(_ f: () -> Void) { f() }
func log(_ s: String) {}
extension Data { func get<T>(_ at: Int, as: T.Type) -> T { withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: T.self) } } }
final class OpusReader {
    let lost = 0, b = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!, frameCapacity: 480)!
    func read(_ d: Data, _ use: (AVAudioPCMBuffer) -> Void) { b.frameLength = 480; let t = d.get(4, as: Float.self); for c in 0..<2 { for k in 0..<480 { b.floatChannelData![c][k] = t + Float(k) / 48000 } }; use(b) }
}
/// Seconds between the PC and the output after 90 s. `silent`: nothing is played then. `held`: what is played then only comes at the end of it.
func age(silent: (Double) -> Bool = { _ in false }, held: Range<Double> = 0..<0) -> Double {
    let p = SoundPlayer(), l = UnsafeMutablePointer<Float>.allocate(capacity: 512), r = UnsafeMutablePointer<Float>.allocate(capacity: 512)
    var due: [(at: Double, d: Data)] = [], n: UInt32 = 0, last = 0.0, out = 0.0, second = 1.0
    for i in 0..<9000 {
        let t = Double(i) * 0.01; if silent(t) { continue }
        n += 1; var d = Data(); withUnsafeBytes(of: n) { d.append(contentsOf: $0) }; withUnsafeBytes(of: Float(t)) { d.append(contentsOf: $0) }
        due.append((max(held.contains(t) ? held.upperBound : t + 0.012 + Double(i * 7 % 5) * 0.001, due.last?.at ?? 0), d))
    }
    var i = 0
    while out < 90 {
        while i < due.count, due[i].at <= out { clock = 1000 + due[i].at; p.pushSmall(due[i].d); i += 1 }
        clock = 1000 + out; if out >= second { second += 1; p.tick() }
        if p.render(l, r, 512), l[511] > 0 { last = out + 511.0 / 48000 - Double(l[511]) }
        out += 512.0 / 48000
    }
    return last
}
var bad = 0
func check(_ what: String, _ ok: Bool, _ s: Double) { print(ok ? "ok   " : "ECHEC", what, "\(Int(s * 1000)) ms"); if !ok { bad += 1 } }
let steady = age()
check("son continu", steady < 0.06, steady)
for (every, long) in [(5.0, 1.0), (7, 1.9), (3, 0.3)] { let a = age(silent: { $0.truncatingRemainder(dividingBy: every) >= every - long }); check("le programme se tait \(long) s toutes les \(Int(every)) s", a < steady + 0.02, a) }
let held = age(held: 80..<80.2); check("le reseau a tout retenu 0,2 s : la reserve reste", held > 0.2 && held < 0.26, held)
exit(bad == 0 ? 0 : 1)
S
swiftc -O -swift-version 5 -target arm64-apple-macos15.0 -o "$D/pause" "$D/Sound.swift" "$D/main.swift"; "$D/pause"

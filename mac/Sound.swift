import AVFoundation
import os

/// Plays what a program of the PC plays. Packets come through Wi-Fi in bursts: a reserve absorbs them, as long as the latest of the last
/// seconds was late, larger after a gap, smaller again when all goes well. The two sound cards never run at exactly the same speed: playing up to 0.4 % faster or slower keeps the reserve level.
final class SoundPlayer {
    private static let rate = 48000.0, size = 48000   // frames in the ring, one second
    private let lock = OSAllocatedUnfairLock()
    private let ring = UnsafeMutablePointer<Float>.allocate(capacity: 2 * SoundPlayer.size)
    private var written = 0, at = 0.0, level = 0.0, playing = false, reserve = 0.06, calm = 0.06
    private var engine: AVAudioEngine?, heard = 0.0
    private(set) var gaps = 0
    private var peak: Float = 0, used = 0, calls = 0, before = (at: 0.0, written: 0)

    init() {
        ring.initialize(repeating: 0, count: 2 * SoundPlayer.size)
        // Headphones plugged in, AirPods taken: the engine stops and has to be started on the new output.
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] n in if let self, let e = engine, n.object as? AVAudioEngine === e { stop(); start() } }
    }

    /// u64 time, then 16 bit stereo at 48 kHz. Reader thread.
    func push(_ d: Data) {
        let n = (d.count - 8) / 4
        guard n > 0 else { return }
        d.withUnsafeBytes { b in
            let s = UnsafeRawBufferPointer(rebasing: b[8...])
            add(n) { Float(Int16(littleEndian: s.loadUnaligned(fromByteOffset: 2 * $0, as: Int16.self))) / 32768 }
        }
    }
    private var opus = OpusReader(), late: [(second: Int, part: Int, least: Double, most: Double)] = [], needed = 0.0, part = 0
    /// In Opus: u32 number, packet.
    func pushSmall(_ d: Data) {
        guard d.count > 4 else { return }
        // How much later than the earliest ones the latest came.
        let now = ProcessInfo.processInfo.systemUptime, l = now - Double(d.get(0, as: UInt32.self)) * 0.01, s = Int(now)
        // It had stopped playing, and its numbers waited: what comes now is only compared with itself. If it was the network, the next ones come sooner.
        if let e = late.last { if abs(l - e.least) > 2 { late = [] } else if l - e.most > 0.1 { part += 1 } }
        if let e = late.last, e.second == s, e.part == part { late[late.count - 1].least = min(late.last!.least, l); late[late.count - 1].most = max(late.last!.most, l) } else { late.append((s, part, l, l)); if late.count > 20 { late.removeFirst() } }
        let need = Dictionary(grouping: late, by: \.part).values.map { $0.map(\.most).max()! - $0.map(\.least).min()! }.max()! + 0.02
        // At first, what this network does is not known yet.
        lock.lock(); needed = min(max(need, late.count < 3 ? 0.12 : 0), 0.3)
        // That was no gap. After 3 s the output starts again (see tick): as it is, a larger reserve hides that.
        if !playing, (0.1..<3).contains(now - heard) { reserve = min(reserve, calm) }
        reserve = max(reserve, needed); lock.unlock()
        opus.read(d) { b in let p = b.floatChannelData!; add(Int(b.frameLength)) { p[$0 & 1][$0 >> 1] } }
    }
    private func add(_ n: Int, _ sample: (Int) -> Float) {
        let now = ProcessInfo.processInfo.systemUptime, first: Bool
        do {
            lock.lock()
            first = now - heard > 1; heard = now
            for i in 0..<2 * n { ring[(2 * written + i) % (2 * SoundPlayer.size)] = sample(i) }
            written += n
            if Double(written) - at > max(0.45, reserve + 0.25) * SoundPlayer.rate { at = Double(written) - reserve * SoundPlayer.rate; level = reserve * SoundPlayer.rate }   // the network held everything back: do not stay late
            lock.unlock()
        }
        if first { DispatchQueue.main.async { [self] in if engine == nil { start() } } }
    }

    private func start() {
        let e = AVAudioEngine(), f = AVAudioFormat(standardFormatWithSampleRate: SoundPlayer.rate, channels: 2)!
        let n = AVAudioSourceNode(format: f) { [unowned self] silent, _, count, list in
            let b = UnsafeMutableAudioBufferListPointer(list)
            silent.pointee = ObjCBool(!render(b[0].mData!.assumingMemoryBound(to: Float.self), b[1].mData!.assumingMemoryBound(to: Float.self), Int(count)))
            return noErr
        }
        e.attach(n); e.connect(n, to: e.mainMixerNode, format: f)
        do { try e.start(); engine = e; log("sound: playing") } catch { log("sound: \(error.localizedDescription)") }
    }
    /// The next packet starts the output again, however soon it comes: a connection may be back at once.
    func stop() { engine?.stop(); engine = nil; lock.lock(); playing = false; at = Double(written); heard = 0; lock.unlock() }

    /// Every second: nothing to play, nothing to run.
    func tick() {
        if engine != nil, ProcessInfo.processInfo.systemUptime - heard > 3 { stop(); log("sound: silent") }
        lock.lock(); reserve = max(needed > 0 ? max(needed, 0.03) : 0.05, reserve * 0.98); lock.unlock()
    }

    /// Sound thread. false: only silence.
    private func render(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ count: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let want = reserve * SoundPlayer.rate, size = SoundPlayer.size
        used += count; calls += 1
        var i = 0
        if !playing, Double(written) - at >= want { playing = true; at = Double(written) - want; level = want }
        if playing {
            level += (Double(written) - at - level) * 0.02
            let step = 1 + max(-0.004, min(0.004, (level - want) / want * 0.01))
            while i < count, at + 1 < Double(written) {
                let k = Int(at), x = Float(at - Double(k)), a = 2 * (k % size), b = 2 * ((k + 1) % size)
                l[i] = ring[a] + (ring[b] - ring[a]) * x; r[i] = ring[a + 1] + (ring[b + 1] - ring[a + 1]) * x
                peak = max(peak, abs(l[i])); at += step; i += 1
            }
            if i < count { playing = false; at = Double(written); gaps += 1; calm = reserve; reserve = min(0.25, reserve * 1.4) }
        }
        let any = i > 0
        while i < count { l[i] = 0; r[i] = 0; i += 1 }
        return any
    }

    /// Tests.
    func stats() -> String {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock(); defer { peak = 0; used = 0; calls = 0; before = (now, written); lock.unlock() }
        return "{\"sound\":\(engine != nil),\"gaps\":\(gaps),\"lost\":\(opus.lost),\"reserve_ms\":\(Int(reserve * 1000)),\"level_ms\":\(Int(level / 48)),\"peak\":\(Int(peak * 32768)),\"in\":\(Int(Double(written - before.written) / (now - before.at))),\"out\":\(Int(Double(used) / (now - before.at))),\"calls\":\(calls)}"
    }
}

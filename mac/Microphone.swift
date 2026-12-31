import AVFoundation

// MARK: - The Mac's microphone, for the programs of the PC

/// The PC says when one of its programs records; only then is the microphone opened, and macOS shows its orange dot.
/// Sent as 16 bit mono at 48 kHz, a few milliseconds at a time (see linux/src/mic.rs).
final class Microphone {
    private let link: Link, work = DispatchQueue(label: "tuxlight.microphone", qos: .userInteractive)
    private var engine: AVAudioEngine?, wanted = false, connected = false
    private static let out = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48000, channels: 1, interleaved: true)!
    private var tone: Timer?   // tests: an A instead of the room

    init(_ l: Link) {
        link = l
        // AirPods taken or put away: again with the new one.
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] n in if let self, let e = engine, n.object as? AVAudioEngine === e { close(); if wanted { open() } } }
    }
    var on: Bool {
        get { shared.object(forKey: "microphone") as? Bool ?? true }
        set { shared.set(newValue, forKey: "microphone"); if connected { tell(); ask() }; if !newValue { listen(false) } }
    }
    private var allowed: Bool { option("--microphone") != nil || AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }
    /// Never a silent microphone in place of the PC's own: only once macOS allows it.
    private func tell() { let on = on && allowed; link.send("m") { $0.put(UInt8(on ? 1 : 0)) } }
    private func ask() {
        guard on, !allowed else { return }
        AVCaptureDevice.requestAccess(for: .audio) { ok in DispatchQueue.main.async { [self] in log("microphone: \(ok ? "allowed" : "refused, the PC keeps its own")"); if connected { tell() } } }
    }
    /// macOS asks for its permission now, not in the middle of the first call. Nothing is opened.
    func hello() { connected = true; tell(); ask() }
    func bye() { connected = false; listen(false) }
    /// Nothing goes through for now; the program of the PC still records.
    func pause(_ yes: Bool) { if yes { close() } else if wanted, on, allowed, engine == nil { open() } }

    /// A program of the PC records, or not any more.
    func listen(_ yes: Bool) {
        guard yes != wanted else { return }
        wanted = yes; log("microphone: \(yes ? "a program of the PC records" : "closed")")
        guard yes, on else { return close() }
        if option("--microphone") == "tone" { return hum() }
        if allowed, engine == nil { open() }
    }

    private func open() {
        let e = AVAudioEngine(), f = e.inputNode.outputFormat(forBus: 0)
        guard f.sampleRate > 0, f.channelCount > 0, let mono = AVAudioFormat(standardFormatWithSampleRate: f.sampleRate, channels: 1), let c = AVAudioConverter(from: mono, to: Microphone.out) else { return log("microphone: none") }
        let sides = min(Int(f.channelCount), 2)
        let sink = AVAudioSinkNode { [weak self] _, count, list in   // sound thread
            let b = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list)), n = Int(count)
            guard let self, let p = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: count), let to = p.floatChannelData?[0] else { return noErr }
            p.frameLength = count
            for i in 0..<n { to[i] = 0 }
            for s in 0..<min(sides, b.count) { if let from = b[s].mData?.assumingMemoryBound(to: Float.self) { for i in 0..<n { to[i] += from[i] / Float(sides) } } }
            work.async { self.give(p, c) }
            return noErr
        }
        e.attach(sink); e.connect(e.inputNode, to: sink, format: f)
        do { try e.start(); engine = e; log("microphone: open, \(Int(f.sampleRate)) Hz") } catch { log("microphone: \(error.localizedDescription)") }
    }
    private func close() { tone?.invalidate(); tone = nil; engine?.stop(); engine = nil }

    private func give(_ p: AVAudioPCMBuffer, _ c: AVAudioConverter) {
        guard let o = AVAudioPCMBuffer(pcmFormat: Microphone.out, frameCapacity: AVAudioFrameCount(Double(p.frameLength) * 48000 / p.format.sampleRate) + 32) else { return }
        var given = false
        c.convert(to: o, error: nil) { _, status in if given { status.pointee = .noDataNow; return nil }; given = true; status.pointee = .haveData; return p }
        if o.frameLength > 0, let d = o.int16ChannelData { link.send("U") { $0.append(Data(bytes: d[0], count: Int(o.frameLength) * 2)) } }
    }
    /// Tests: through the same converter, at the rate of another microphone.
    private func hum() {
        let f = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!, c = AVAudioConverter(from: f, to: Microphone.out)!, start = ProcessInfo.processInfo.systemUptime; var at = 0
        tone = Timer(timeInterval: 0.01, repeats: true) { [unowned self] _ in
            while Double(at) < (ProcessInfo.processInfo.systemUptime - start) * 44100 {
                let p = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 512)!; p.frameLength = 512
                for i in 0..<512 { p.floatChannelData![0][i] = Float(sin(2 * .pi * 440 * Double(at + i) / 44100)) * 0.25 }
                at += 512; work.async { self.give(p, c) }
            }
        }
        RunLoop.main.add(tone!, forMode: .common)
    }
}

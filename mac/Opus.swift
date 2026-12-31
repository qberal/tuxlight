import AVFoundation

// MARK: - Sound in small packets of 10 ms, over UDP (see linux/src/opus.rs)

private func opus(_ channels: UInt32) -> AVAudioFormat? {
    var d = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 480, mBytesPerFrame: 0, mChannelsPerFrame: channels, mBitsPerChannel: 0, mReserved: 0)
    return AVAudioFormat(streamDescription: &d)
}

/// u32 number, one packet of stereo sound. Lost ones are replaced by the end of the one before, fading.
final class OpusReader {
    private let from = opus(2)!, to = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    private lazy var converter = AVAudioConverter(from: from, to: to)
    private var last: UInt32?, before: AVAudioPCMBuffer?
    private(set) var lost = 0

    func read(_ d: Data, _ use: (AVAudioPCMBuffer) -> Void) {
        guard d.count > 4, let converter else { return }
        let n = d.get(0, as: UInt32.self), size = d.count - 4
        if let l = last, n > l + 1, n - l < 12, let b = before, let p = b.floatChannelData {
            for i in 1..<(n - l) {
                lost += 1
                for c in 0..<2 { for k in 0..<Int(b.frameLength) { p[c][k] *= i == 1 ? 1 - 0.7 * Float(k) / Float(b.frameLength) : 0.3 } }
                use(b)
            }
        }
        last = n
        let c = AVAudioCompressedBuffer(format: from, packetCapacity: 1, maximumPacketSize: 1500)
        d.withUnsafeBytes { c.data.copyMemory(from: $0.baseAddress! + 4, byteCount: size) }
        c.byteLength = UInt32(size); c.packetCount = 1
        c.packetDescriptions![0] = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(size))
        let out = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: 1024)!
        var given = false, e: NSError?
        converter.convert(to: out, error: &e) { _, s in if given { s.pointee = .noDataNow; return nil }; given = true; s.pointee = .haveData; return c }
        if let e { log("opus: \(e.localizedDescription)") }
        guard out.frameLength > 0 else { return }
        before = out; use(out)
    }
}

/// The microphone: 16 bit mono in, numbered packets out.
final class OpusWriter {
    private let from = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48000, channels: 1, interleaved: true)!, to = opus(1)!
    private lazy var converter: AVAudioConverter? = { let c = AVAudioConverter(from: from, to: to); c?.bitRate = 64000; return c }()
    private var rest: [Int16] = [], number: UInt32 = 0

    /// nil: this Mac cannot.
    func write(_ pcm: Data) -> [Data]? {
        guard let converter else { return nil }
        pcm.withUnsafeBytes { rest.append(contentsOf: $0.bindMemory(to: Int16.self)) }
        var all: [Data] = []
        while rest.count >= 480 {
            let b = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: 480)!; b.frameLength = 480
            for i in 0..<480 { b.int16ChannelData![0][i] = rest[i] }
            rest.removeFirst(480)
            let out = AVAudioCompressedBuffer(format: to, packetCapacity: 4, maximumPacketSize: max(converter.maximumOutputPacketSize, 512))
            var given = false, e: NSError?
            converter.convert(to: out, error: &e) { _, s in if given { s.pointee = .noDataNow; return nil }; given = true; s.pointee = .haveData; return b }
            if e != nil { return nil }
            for i in 0..<Int(out.packetCount) {
                let p = out.packetDescriptions![i]; number += 1
                var d = Data(); d.put(number); d.append(Data(bytes: out.data + Int(p.mStartOffset), count: Int(p.mDataByteSize))); all.append(d)
            }
        }
        return all
    }
}

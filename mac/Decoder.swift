import VideoToolbox

// MARK: - Video

final class Decoder {
    private var format: CMVideoFormatDescription?
    private var session: VTDecompressionSession?

    enum Picture { case image(CVPixelBuffer), unseen }

    /// Annex B in, BGRA surface out. nil means: ask for a keyframe. `unseen`: only the pictures after it need it.
    /// It is not converted then, but a decoder may do so all the same.
    func decode(_ data: Data, from start: Int, unseen: Bool = false) -> Picture? {
        var sets: [Data] = [], avcc = Data(capacity: data.count)
        data.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            var i = start, nal = -1
            let n = b.count
            func close(_ end: Int) {
                guard nal >= 0, end > nal else { return }
                let type = (b[nal] >> 1) & 0x3f, body = UnsafeRawBufferPointer(rebasing: b[nal..<end])
                if (32...34).contains(type) { sets.append(Data(body)) }
                else if type < 32 { avcc.put(UInt32(end - nal).bigEndian); avcc.append(contentsOf: body) }
            }
            while i + 2 < n {
                if b[i + 2] > 1 { i += 3; continue }
                if b[i] == 0 && b[i + 1] == 0 && b[i + 2] == 1 { close(i > start && b[i - 1] == 0 ? i - 1 : i); nal = i + 3; i += 3 } else { i += 1 }
            }
            close(n)
        }
        if sets.count >= 3 { configure(sets) }
        guard let session, let format, !avcc.isEmpty else { return nil }
        var block: CMBlockBuffer?, sample: CMSampleBuffer?, size = avcc.count, result = unseen ? Picture.unseen : nil
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: nil, customBlockSource: nil,
                                           offsetToData: 0, dataLength: size, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let block else { return nil }
        _ = avcc.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: size) }
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0,
                                  sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        guard let sample else { return nil }
        // Without the async flag the handler runs before this returns.
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: unseen ? ._DoNotOutputFrame : [], infoFlagsOut: nil) { st, _, image, _, _ in
            if st != noErr { result = nil; log("decode: \(st)") } else if let image { result = .image(image) }
        }
        if status != noErr { log("decode call: \(status)"); if unseen { return nil } }
        return result
    }

    private func configure(_ sets: [Data]) {
        var f: CMFormatDescription?
        let ptrs = sets.map { s in let p = UnsafeMutablePointer<UInt8>.allocate(capacity: s.count); s.copyBytes(to: p, count: s.count); return UnsafePointer(p) }
        defer { ptrs.forEach { UnsafeMutablePointer(mutating: $0).deallocate() } }
        CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: sets.count, parameterSetPointers: ptrs,
            parameterSetSizes: sets.map(\.count), nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &f)
        guard let f else { log("bad parameter sets"); return }
        if let session, VTDecompressionSessionCanAcceptFormatDescription(session, formatDescription: f) { format = f; return }
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil; format = f
        let attrs: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
                                      kCVPixelBufferMetalCompatibilityKey: true]
        let st = VTDecompressionSessionCreate(allocator: nil, formatDescription: f, decoderSpecification: nil,
                                              imageBufferAttributes: attrs as CFDictionary, outputCallback: nil, decompressionSessionOut: &session)
        guard st == noErr, let session else { log("decoder: \(st)"); return }
        VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        var hw: CFTypeRef?
        withUnsafeMutablePointer(to: &hw) { _ = VTSessionCopyProperty(session, key: kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder, allocator: nil, valueOut: $0) }
        let d = CMVideoFormatDescriptionGetDimensions(f)
        if !warming { log("decoder \(d.width)x\(d.height) hardware=\(hw as? Bool ?? false)") }
    }

    /// VideoToolbox takes 0.1 s to start, once in each process: with a black picture it does so before a window waits for its first one.
    static func warmUp() { DispatchQueue.global(qos: .userInitiated).async { let d = Decoder(); d.warming = true; _ = d.decode(black, from: 0) } }
    /// HEVC 4:4:4, 128x128. 4:2:0 and the other sizes gain as much from it.
    private static let black = Data(base64Encoded: "AAAAAUABDAH//wQIAAADAJ4oAAADAAAeugJAAAAAAUIBAQQIAAADAJ4oAAADAAAekAIEBAst0lJheAtQEBAQQAAAAwBAAAADAEIAAAABRAHAcDBgMSAAAAEoAawtI83AE6/7VfgZ5BZmgEwepGeAIqAu")!
    private var warming = false

    deinit { if let session { VTDecompressionSessionInvalidate(session) } }
}


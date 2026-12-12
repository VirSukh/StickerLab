import AVFoundation
import Foundation

/// Mono Opus at 48 kHz in an Ogg container (.opus), what WhatsApp's own sound stickers use.
/// iOS encodes Opus (AudioToolbox) but only writes it in CAF: the Ogg pages are written here
/// (RFC 7845: OpusHead page, OpusTags page, then the audio packets).
enum OggOpusEncoder {
    static let sampleRate = 48_000.0
    static let frameSize: UInt32 = 960 // 20 ms
    static let bitrate = 32_000
    /// Encoder delay declared to the decoder (libopus' usual value at 48 kHz).
    static let preSkip: UInt16 = 312

    static func encode(_ source: URL, maxDuration: Double) async throws -> Data {
        let samples = try await readMono48k(source, maxDuration: maxDuration)
        guard !samples.isEmpty else { throw AppError("Suono vuoto.") }
        let packets = try opusPackets(samples)
        // Anything WhatsApp could not decode rejects the whole pack: on doubt, M4A instead.
        guard !packets.isEmpty, packets.allSatisfy({ samplesIn($0) > 0 }),
              packets.reduce(0, { $0 + samplesIn($1) }) > Int(preSkip) else {
            throw AppError("Codifica Opus non riuscita.")
        }
        return oggFile(packets: packets, sampleCount: samples.count)
    }

    // MARK: PCM

    /// Decodes the first `maxDuration` seconds as 48 kHz mono Float32.
    private static func readMono48k(_ source: URL, maxDuration: Double) async throws -> [Float] {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw AppError("Il suono non è leggibile.")
        }
        let total = try await asset.load(.duration)
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTimeMinimum(total, CMTime(seconds: maxDuration, preferredTimescale: 600)))
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = kAudioChannelLayoutTag_Mono
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVChannelLayoutKey: Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size),
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        guard reader.canAdd(output) else { throw AppError("Lettura del suono non disponibile.") }
        reader.add(output)
        guard reader.startReading() else {
            throw AppError("Lettura del suono non riuscita: \(reader.error?.localizedDescription ?? "")")
        }
        var samples: [Float] = []
        let limit = Int(sampleRate * maxDuration)
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            let count = length / MemoryLayout<Float>.size
            guard count > 0 else { continue }
            var chunk = [Float](repeating: 0, count: count)
            let status = chunk.withUnsafeMutableBytes { raw in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size, destination: raw.baseAddress!)
            }
            if status == kCMBlockBufferNoErr { samples += chunk }
            if samples.count >= limit { break }
        }
        if reader.status == .failed {
            throw AppError("Lettura del suono non riuscita: \(reader.error?.localizedDescription ?? "")")
        }
        reader.cancelReading()
        return Array(samples.prefix(limit))
    }

    // MARK: Opus

    private static func opusPackets(_ samples: [Float]) throws -> [Data] {
        guard let pcmFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let pcm = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = pcm.floatChannelData?[0] else {
            throw AppError("Codifica Opus non disponibile.")
        }
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        pcm.frameLength = AVAudioFrameCount(samples.count)

        var description = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatOpus, mFormatFlags: 0,
            mBytesPerPacket: 0, mFramesPerPacket: frameSize, mBytesPerFrame: 0,
            mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0
        )
        guard let opusFormat = AVAudioFormat(streamDescription: &description),
              let converter = AVAudioConverter(from: pcmFormat, to: opusFormat) else {
            throw AppError("Codifica Opus non disponibile su questo iPhone.")
        }
        if let rates = converter.applicableEncodeBitRates?.map(\.intValue), !rates.isEmpty {
            converter.bitRate = rates.min(by: { abs($0 - bitrate) < abs($1 - bitrate) }) ?? rates[0]
        }
        let maxPacket = max(converter.maximumOutputPacketSize, 1500)
        let output = AVAudioCompressedBuffer(format: opusFormat, packetCapacity: 64, maximumPacketSize: maxPacket)

        var packets: [Data] = []
        var fed = false
        for _ in 0..<10_000 {
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, inputStatus in
                if fed {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                fed = true
                inputStatus.pointee = .haveData
                return pcm
            }
            if status == .error {
                throw AppError("Codifica Opus non riuscita: \(error?.localizedDescription ?? "")")
            }
            if let descriptions = output.packetDescriptions {
                for index in 0..<Int(output.packetCount) {
                    let packet = descriptions[index]
                    guard packet.mDataByteSize > 0 else { continue }
                    packets.append(Data(bytes: output.data.advanced(by: Int(packet.mStartOffset)), count: Int(packet.mDataByteSize)))
                }
            }
            if status == .endOfStream || (status == .inputRanDry && output.packetCount == 0) { break }
        }
        return packets
    }

    // MARK: Ogg

    private static func oggFile(packets: [Data], sampleCount: Int) -> Data {
        let serial = UInt32.random(in: 1...UInt32.max)
        var file = Data()
        var sequence: UInt32 = 0

        var head = Data("OpusHead".utf8)
        head.append(1)                      // version
        head.append(1)                      // channels
        head.append(le16(preSkip))
        head.append(le32(UInt32(sampleRate)))
        head.append(le16(0))                // output gain
        head.append(0)                      // mapping family
        file.append(page(packets: [head], granule: 0, serial: serial, sequence: &sequence, flags: 0x02))

        let vendor = Data("StickerLab".utf8)
        var tags = Data("OpusTags".utf8)
        tags.append(le32(UInt32(vendor.count)))
        tags.append(vendor)
        tags.append(le32(0))                // no comments
        file.append(page(packets: [tags], granule: 0, serial: serial, sequence: &sequence, flags: 0))

        // Audio: about one second of packets per page (a page holds at most 255 lacing values).
        // Granule positions count every decoded sample, pre-skip included (RFC 7845 §4),
        // taken from each packet's own TOC; the last page may only trim, never extend.
        let decoded = packets.reduce(UInt64(0)) { $0 + UInt64(samplesIn($1)) }
        let finalGranule = min(UInt64(preSkip) + UInt64(sampleCount), decoded)
        var granule: UInt64 = 0
        var index = 0
        while index < packets.count {
            var group: [Data] = []
            var lacing = 0
            while index < packets.count, group.count < 50 {
                let needed = packets[index].count / 255 + 1
                if lacing + needed > 255 { break }
                lacing += needed
                group.append(packets[index])
                granule += UInt64(samplesIn(packets[index]))
                index += 1
            }
            let last = index >= packets.count
            file.append(page(packets: group, granule: last ? finalGranule : granule,
                             serial: serial, sequence: &sequence, flags: last ? 0x04 : 0))
        }
        return file
    }

    /// Samples (at 48 kHz) an Opus packet decodes to, from its TOC byte (RFC 6716 §3.1); 0 if malformed.
    static func samplesIn(_ packet: Data) -> Int {
        guard let toc = packet.first else { return 0 }
        let config = Int(toc >> 3)
        let frame: Int
        switch config {
        case 0...11: frame = [480, 960, 1920, 2880][config % 4]      // SILK: 10/20/40/60 ms
        case 12...15: frame = [480, 960][config % 2]                 // Hybrid: 10/20 ms
        default: frame = [120, 240, 480, 960][(config - 16) % 4]     // CELT: 2.5/5/10/20 ms
        }
        let frames: Int
        switch toc & 0x03 {
        case 0: frames = 1
        case 1, 2: frames = 2
        default:
            guard packet.count >= 2 else { return 0 }
            frames = Int(packet[packet.startIndex + 1] & 0x3F)
        }
        let total = frame * frames
        return total > 0 && total <= 5760 ? total : 0 // at most 120 ms per packet
    }

    private static func page(packets: [Data], granule: UInt64, serial: UInt32, sequence: inout UInt32, flags: UInt8) -> Data {
        var segments: [UInt8] = []
        for packet in packets {
            var remaining = packet.count
            while remaining >= 255 {
                segments.append(255)
                remaining -= 255
            }
            segments.append(UInt8(remaining))
        }
        var page = Data("OggS".utf8)
        page.append(0)                      // version
        page.append(flags)
        page.append(le64(granule))
        page.append(le32(serial))
        page.append(le32(sequence))
        page.append(le32(0))                // CRC, filled below
        page.append(UInt8(segments.count))
        page.append(contentsOf: segments)
        for packet in packets { page.append(packet) }
        let crc = oggCRC(page)
        page.replaceSubrange(22..<26, with: le32(crc))
        sequence += 1
        return page
    }

    private static let crcTable: [UInt32] = (0..<256).map { index -> UInt32 in
        var value = UInt32(index) << 24
        for _ in 0..<8 {
            value = value & 0x8000_0000 != 0 ? (value << 1) ^ 0x04C1_1DB7 : value << 1
        }
        return value
    }

    /// Ogg's CRC-32: polynomial 0x04C11DB7, no reflection, initial value and final xor 0.
    private static func oggCRC(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0
        for byte in data {
            crc = (crc << 8) ^ crcTable[Int(((crc >> 24) ^ UInt32(byte)) & 0xFF)]
        }
        return crc
    }

    private static func le16(_ value: UInt16) -> Data { Data([UInt8(value & 0xFF), UInt8(value >> 8)]) }
    private static func le32(_ value: UInt32) -> Data { Data((0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
    private static func le64(_ value: UInt64) -> Data { Data((0..<8).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
}

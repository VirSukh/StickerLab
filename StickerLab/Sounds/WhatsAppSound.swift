import AVFoundation
import Foundation

/// A sticker's sound in the form WhatsApp accepts inside a pack (`sound_data`, from December 2026):
/// Opus in Ogg (recommended: it also plays for whoever receives the sticker), or AAC in M4A
/// without an edit list as a fallback; at most 10 s and 1 MB; mono.
/// See https://github.com/WhatsApp/stickers/blob/main/iOS/README.md#sticker-sounds
enum WhatsAppSound {
    static let maxBytes = 1_000_000
    /// Kept a little under WhatsApp's 10 s: encoders add a few milliseconds of padding.
    static let maxDuration = 9.8
    static let bitrate = 64_000

    private static var cacheFolder: URL {
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("whatsapp-sounds", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Sound bytes for `source` (any audio file the sticker keeps). Converted once, then cached:
    /// sticker sounds get a new file name whenever they change.
    static func data(for source: URL) async throws -> Data {
        let size = (try? FileManager.default.attributesOfItem(atPath: source.path))?[.size] as? Int ?? 0
        let cached = cacheFolder.appendingPathComponent("\(source.deletingPathExtension().lastPathComponent)-\(size)-v2.opus")
        if let data = try? Data(contentsOf: cached), !data.isEmpty { return data }

        let data: Data
        if let opus = try? await OggOpusEncoder.encode(source, maxDuration: maxDuration), opus.count <= maxBytes {
            data = opus
        } else {
            let encoded = try await encode(source)
            defer { try? FileManager.default.removeItem(at: encoded) }
            data = MP4EditList.strip(try Data(contentsOf: encoded))
        }
        guard data.count <= maxBytes else { throw AppError("Suono troppo pesante per WhatsApp.") }
        try? data.write(to: cached, options: .atomic)
        return data
    }

    private static var monoLayout: Data {
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = kAudioChannelLayoutTag_Mono
        return Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
    }

    /// Mono AAC at 64 kbps, first `maxDuration` seconds.
    private static func encode(_ source: URL) async throws -> URL {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw AppError("Il suono non è leggibile.")
        }
        let total = try await asset.load(.duration)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("whatsapp-sounds", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let output = folder.appendingPathComponent("\(UUID().uuidString).m4a")

        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTimeMinimum(total, CMTime(seconds: maxDuration, preferredTimescale: 600)))
        let readerOutput = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVChannelLayoutKey: monoLayout,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        let writer = try AVAssetWriter(outputURL: output, fileType: .m4a)
        // moov after the audio: removing the edit list then moves no sample.
        writer.shouldOptimizeForNetworkUse = false
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVChannelLayoutKey: monoLayout,
            AVEncoderBitRateKey: bitrate,
        ])
        input.expectsMediaDataInRealTime = false
        guard reader.canAdd(readerOutput), writer.canAdd(input) else {
            throw AppError("Conversione del suono non disponibile.")
        }
        reader.add(readerOutput)
        writer.add(input)
        guard reader.startReading(), writer.startWriting() else {
            throw AppError("Conversione del suono non riuscita: \((reader.error ?? writer.error)?.localizedDescription ?? "")")
        }
        writer.startSession(atSourceTime: .zero)

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            input.requestMediaDataWhenReady(on: DispatchQueue(label: "whatsapp-sound")) {
                while input.isReadyForMoreMediaData {
                    guard let sample = readerOutput.copyNextSampleBuffer(), input.append(sample) else {
                        input.markAsFinished()
                        continuation.resume()
                        return
                    }
                }
            }
        }
        if reader.status == .failed {
            writer.cancelWriting()
            throw AppError("Conversione del suono non riuscita: \(reader.error?.localizedDescription ?? "")")
        }
        await withCheckedContinuation { continuation in
            writer.finishWriting { continuation.resume() }
        }
        guard writer.status == .completed else {
            throw AppError("Conversione del suono non riuscita: \(writer.error?.localizedDescription ?? "")")
        }
        return output
    }
}

/// Removes edit lists (`edts` boxes) from an MP4/M4A, as WhatsApp asks
/// (ffmpeg's `-use_editlist 0`). iOS writes one for AAC's start padding.
enum MP4EditList {
    private struct Box {
        let start: Int
        let end: Int
        let header: Int
        let type: String
    }

    private static let containers: Set<String> = ["moov", "trak", "mdia", "minf", "stbl"]

    static func strip(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        guard let top = boxes(bytes, from: 0, to: bytes.count),
              let moov = top.first(where: { $0.type == "moov" }) else { return data }
        let removed = editListBytes(bytes, moov)
        guard removed > 0 else { return data }
        // When the audio comes after moov, its offsets move back by what is removed.
        let samplesAfter = top.contains { $0.type == "mdat" && $0.start > moov.start }
        let delta = samplesAfter ? -removed : 0
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        for box in top {
            if box.type == "moov" {
                guard let rebuilt = rebuild(bytes, box, delta: delta) else { return data }
                out += rebuilt
            } else {
                out += bytes[box.start..<box.end]
            }
        }
        return Data(out)
    }

    private static func boxes(_ bytes: [UInt8], from: Int, to: Int) -> [Box]? {
        var list: [Box] = []
        var offset = from
        while offset + 8 <= to {
            var size = Int(read32(bytes, offset))
            var header = 8
            if size == 1 {
                guard offset + 16 <= to else { return nil }
                size = Int(read64(bytes, offset + 8))
                header = 16
            } else if size == 0 {
                size = to - offset
            }
            guard size >= header, offset + size <= to else { return nil }
            let type = String(bytes: bytes[(offset + 4)..<(offset + 8)], encoding: .isoLatin1) ?? ""
            list.append(Box(start: offset, end: offset + size, header: header, type: type))
            offset += size
        }
        return list
    }

    private static func editListBytes(_ bytes: [UInt8], _ box: Box) -> Int {
        if box.type == "edts" { return box.end - box.start }
        guard containers.contains(box.type),
              let children = boxes(bytes, from: box.start + box.header, to: box.end) else { return 0 }
        return children.reduce(0) { $0 + editListBytes(bytes, $1) }
    }

    private static func rebuild(_ bytes: [UInt8], _ box: Box, delta: Int) -> [UInt8]? {
        if containers.contains(box.type) {
            guard let children = boxes(bytes, from: box.start + box.header, to: box.end) else { return nil }
            var body: [UInt8] = []
            for child in children where child.type != "edts" {
                guard let rebuilt = rebuild(bytes, child, delta: delta) else { return nil }
                body += rebuilt
            }
            return be32(UInt32(8 + body.count)) + Array(box.type.utf8) + body
        }
        var copy = Array(bytes[box.start..<box.end])
        guard delta != 0, box.type == "stco" || box.type == "co64" else { return copy }
        // Full box: version/flags, entry count, then the chunk offsets.
        let wide = box.type == "co64"
        let base = box.header + 4
        guard copy.count >= base + 4 else { return nil }
        let count = Int(read32(copy, base))
        let step = wide ? 8 : 4
        guard copy.count >= base + 4 + count * step else { return nil }
        for index in 0..<count {
            let at = base + 4 + index * step
            if wide {
                let value = Int64(read64(copy, at)) + Int64(delta)
                copy.replaceSubrange(at..<(at + 8), with: be64(UInt64(max(0, value))))
            } else {
                let value = Int64(read32(copy, at)) + Int64(delta)
                copy.replaceSubrange(at..<(at + 4), with: be32(UInt32(max(0, value))))
            }
        }
        return copy
    }

    private static func read32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        bytes[at..<(at + 4)].reduce(0) { $0 << 8 | UInt32($1) }
    }

    private static func read64(_ bytes: [UInt8], _ at: Int) -> UInt64 {
        bytes[at..<(at + 8)].reduce(0) { $0 << 8 | UInt64($1) }
    }

    private static func be32(_ value: UInt32) -> [UInt8] {
        (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - 8 * $0)) }
    }

    private static func be64(_ value: UInt64) -> [UInt8] {
        (0..<8).map { UInt8(truncatingIfNeeded: value >> (56 - 8 * $0)) }
    }
}

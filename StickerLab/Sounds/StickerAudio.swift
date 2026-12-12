import AVFoundation
import Foundation

/// Sound kept next to a sticker (Documents/Packs/<pack>/<id>.m4a).
/// The sound plays in the app, goes into packs sent to WhatsApp (see WhatsAppSound)
/// and into the "video with sound" for WhatsApp's own sticker creator.
enum StickerAudio {
    /// Longest sound kept with a sticker (an animated sticker lasts up to 10 s).
    static let maxDuration = 10.0

    static func hasAudio(_ url: URL) async -> Bool {
        let tracks = (try? await AVURLAsset(url: url).loadTracks(withMediaType: .audio)) ?? []
        return !tracks.isEmpty
    }

    /// Cuts `duration` seconds of sound from `source` (audio file or video) into a small M4A.
    /// nil when the file has no sound.
    static func clip(_ source: URL, start: Double, duration: Double) async throws -> URL? {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return nil }
        let total = try await asset.load(.duration)
        let begin = CMTimeMinimum(CMTime(seconds: max(0, start), preferredTimescale: 600), total)
        let available = CMTimeSubtract(total, begin)
        let wanted = CMTime(seconds: min(max(duration, 0.3), maxDuration), preferredTimescale: 600)
        let length = CMTimeMinimum(wanted, available)
        guard length.seconds > 0.05 else { return nil }

        // Audio-only composition: the export never touches the picture of a video.
        let composition = AVMutableComposition()
        guard let out = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
        try out.insertTimeRange(CMTimeRange(start: begin, duration: length), of: track, at: .zero)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sticker-audio", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let output = folder.appendingPathComponent("\(UUID().uuidString).m4a")
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw AppError("Impossibile salvare l'audio.")
        }
        session.outputURL = output
        session.outputFileType = .m4a
        await session.export()
        guard session.status == .completed else {
            throw AppError("Salvataggio dell'audio non riuscito: \(session.error?.localizedDescription ?? "")")
        }
        return output
    }
}

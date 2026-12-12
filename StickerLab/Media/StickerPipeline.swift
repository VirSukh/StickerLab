import CoreGraphics
import Foundation
import Vision
import CoreImage

enum StickerPipeline {
    /// Seconds taken from a video when importing: the whole clip, up to WhatsApp's 10 s.
    static let defaultVideoSeconds = StickerEncoder.maxDuration

    static func makeSticker(from media: DecodedMedia, settings: EditSettings, animated: Bool) throws -> Data {
        var source = media
        if source.isAnimated, settings.trimEnd > 0 {
            source = source.trimmed(start: settings.trimStart, end: settings.trimEnd)
        }
        if animated {
            if settings.shimmer, settings.effect.canShimmer {
                let sequence = shimmerSequence(source, settings: settings)
                return try StickerEncoder.encodeAnimated(sequence) { $0 }
            }
            return try StickerEncoder.encodeAnimated(source) { StickerRenderer.render($0, settings) }
        }
        let frameIndex = source.isAnimated ? source.frameIndex(at: 0) : 0
        guard let rendered = StickerRenderer.render(source.frames[frameIndex], settings) else {
            throw AppError("Rendering non riuscito.")
        }
        return try StickerEncoder.encodeStatic(rendered)
    }

    static let shimmerCycle = 1.6

    /// Renders frames with a moving foil/glitter phase. Still images become a 1.6 s loop.
    static func shimmerSequence(_ media: DecodedMedia, settings: EditSettings) -> DecodedMedia {
        let step = 1.0 / 12
        let total = media.isAnimated ? min(media.totalDuration, StickerEncoder.maxDuration) : shimmerCycle
        var frames: [CGImage] = []
        var durations: [Double] = []
        var time = 0.0
        while time < total - 0.001 {
            var current = settings
            current.phase = time / shimmerCycle
            let frame = media.frames[media.frameIndex(at: time)]
            if let rendered = StickerRenderer.render(frame, current) {
                frames.append(rendered)
                durations.append(step)
            }
            time += step
        }
        return frames.isEmpty ? media : DecodedMedia(frames: frames, durations: durations)
    }

    /// Frames with all edits applied (512×512), e.g. for the video-with-audio export.
    static func renderFrames(_ media: DecodedMedia, settings: EditSettings) -> DecodedMedia {
        var source = media
        if source.isAnimated, settings.trimEnd > 0 {
            source = source.trimmed(start: settings.trimStart, end: settings.trimEnd)
        }
        source = source.limited(maxDuration: StickerEncoder.maxDuration)
        if settings.shimmer, settings.effect.canShimmer {
            return shimmerSequence(source, settings: settings)
        }
        var frames: [CGImage] = []
        var durations: [Double] = []
        for (index, frame) in source.frames.enumerated() {
            if let rendered = StickerRenderer.render(frame, settings) {
                frames.append(rendered)
                durations.append(source.durations[index])
            }
        }
        return frames.isEmpty ? source : DecodedMedia(frames: frames, durations: durations)
    }

    static func loadDefault(_ item: ImportItem, videoSeconds: Double = defaultVideoSeconds) async throws -> DecodedMedia {
        let url = item.fileURL
        if MediaDecoder.sniff(url) == .video {
            let duration = try await MediaDecoder.videoDuration(url)
            return try await MediaDecoder.decodeVideo(url, start: 0, end: min(duration, videoSeconds))
        }
        return try await Task.detached(priority: .userInitiated) {
            try MediaDecoder.decodeImage(at: url)
        }.value
    }

    /// Import without the editor (batch): default framing, no text.
    static func makeDefaultSticker(from item: ImportItem, animated: Bool) async throws -> Data {
        // Animated: the whole clip, shortened only if it cannot fit in 500 KB.
        if animated { return try await makeFullLengthSticker(from: item, animated: true) }
        let media = try await loadDefault(item)
        return try await Task.detached(priority: .userInitiated) {
            try makeSticker(from: media, settings: EditSettings(), animated: animated)
        }.value
    }

    /// Quick save: the whole clip, up to WhatsApp's 10 s.
    /// If it cannot fit in the size limit, it is shortened instead of failing.
    static func makeFullLengthSticker(from item: ImportItem, animated: Bool) async throws -> Data {
        guard animated else { return try await makeDefaultSticker(from: item, animated: false) }
        let media = try await loadDefault(item, videoSeconds: StickerEncoder.maxDuration)
        return try await Task.detached(priority: .userInitiated) { () throws -> Data in
            var seconds = min(media.totalDuration, StickerEncoder.maxDuration)
            while true {
                do {
                    let clip = media.limited(maxDuration: seconds)
                    return try makeSticker(from: clip, settings: EditSettings(), animated: true)
                } catch {
                    guard seconds > 2 else { throw error }
                    seconds *= 0.7
                }
            }
        }.value
    }

    /// 96×96 PNG (≤ 50 KB) from the first frame of a sticker.
    static func trayPNG(fromWebP data: Data) -> Data? {
        guard let media = WebPCodec.decode(data, maxFrames: 1),
              let frame = media.frames.first,
              let tray = ImageUtils.fittedSquare(frame, side: 96) else { return nil }
        return ImageUtils.pngData(tray)
    }
}

/// iOS 15+: cuts out people (fallback when subject lifting is unavailable).
enum PersonCutout {
    static func apply(to media: DecodedMedia) -> DecodedMedia? {
        let context = CIContext()
        var frames: [CGImage] = []
        for frame in media.frames {
            guard let cut = cutout(frame, context: context) else {
                if frames.isEmpty { return nil }
                frames.append(frames[frames.count - 1])
                continue
            }
            frames.append(cut)
        }
        return DecodedMedia(frames: frames, durations: media.durations)
    }

    static func cutout(_ image: CGImage, context: CIContext) -> CGImage? {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .accurate
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
            guard let mask = request.results?.first?.pixelBuffer else { return nil }
            let input = CIImage(cgImage: image)
            var maskImage = CIImage(cvPixelBuffer: mask)
            maskImage = maskImage.transformed(by: CGAffineTransform(
                scaleX: input.extent.width / maskImage.extent.width,
                y: input.extent.height / maskImage.extent.height
            ))
            let output = input.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: CIImage.empty(),
                kCIInputMaskImageKey: maskImage,
            ])
            return context.createCGImage(output, from: input.extent)
        } catch {
            return nil
        }
    }
}

@available(iOS 17.0, *)
enum BackgroundRemover {
    /// Each subject found in the image, cut out on its own (for "choose the subject").
    static func subjects(in image: CGImage) -> [(index: Int, image: CGImage)] {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        let context = CIContext()
        guard (try? handler.perform([request])) != nil, let result = request.results?.first else { return [] }
        return result.allInstances.prefix(6).compactMap { instance in
            guard let buffer = try? result.generateMaskedImage(
                ofInstances: IndexSet(integer: instance), from: handler, croppedToInstancesExtent: false
            ) else { return nil }
            let ci = CIImage(cvPixelBuffer: buffer)
            return context.createCGImage(ci, from: ci.extent).map { (instance, $0) }
        }
    }

    /// Cuts out the foreground subjects of every frame. Returns nil if no subject is found.
    static func apply(to media: DecodedMedia) -> DecodedMedia? {
        var frames: [CGImage] = []
        let context = CIContext()
        for frame in media.frames {
            guard let cut = removeBackground(frame, context: context) else {
                if frames.isEmpty { return nil }
                frames.append(frames[frames.count - 1])
                continue
            }
            frames.append(cut)
        }
        return DecodedMedia(frames: frames, durations: media.durations)
    }

    static func removeBackground(_ image: CGImage, context: CIContext) -> CGImage? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
            guard let result = request.results?.first else { return nil }
            let buffer = try result.generateMaskedImage(
                ofInstances: result.allInstances, from: handler, croppedToInstancesExtent: false
            )
            let ciImage = CIImage(cvPixelBuffer: buffer)
            return context.createCGImage(ciImage, from: ciImage.extent)
        } catch {
            return nil
        }
    }
}

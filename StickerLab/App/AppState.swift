import SwiftUI
import Photos

enum AppTab: Hashable {
    case packs, importer, sevenTV, memes, settings
}

/// A local media file ready to be turned into a sticker.
struct ImportItem: Identifiable {
    let id = UUID()
    let fileURL: URL
    var sourceURL: String?
    var name: String?
    /// Imgflip template: the editor opens with top/bottom meme text.
    var memeTemplate = false
    /// Editing a sticker already in a pack: saving replaces it.
    var replacing: StickerRef?
    var emojis: [String]?
    /// Sound of the sticker being edited.
    var audioURL: URL?
}

struct StickerRef: Hashable {
    let packID: UUID
    let stickerID: UUID
}

struct BatchRequest: Identifiable {
    let id = UUID()
    let items: [ImportItem]
    var suggestedPackName: String?
    var suggestedAnimated: Bool
    /// Start on "Nuovo pacchetto" instead of the last pack used.
    var newPack = false
}

@MainActor
final class AppState: ObservableObject {
    @Published var selectedTab: AppTab = .packs
    @Published var editorItem: ImportItem?
    @Published var batchRequest: BatchRequest?
    @Published var busyMessage: String?
    @Published var alertMessage: String?
    /// Link received through the `stickerlab://import?url=` scheme.
    @Published var pendingLink: String?
    /// Pack that new stickers should go to by default.
    @Published var preferredPackID: UUID?
    /// Step-by-step log of the last imports (Impostazioni → Registro importazione).
    @Published var importLog: [String] = []

    func logImport(_ text: String) {
        let time = Date().formatted(date: .omitted, time: .standard)
        importLog.insert("\(time)  \(text)", at: 0)
        if importLog.count > 60 { importLog.removeLast(importLog.count - 60) }
    }

    /// Alerts set while a picker/sheet is closing get lost: show them a moment later.
    func alertLater(_ message: String) {
        Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            alertMessage = message
        }
    }

    /// Short confirmation shown at the top of the screen.
    @Published var toast: String?
    /// Navigation path of the Packs tab.
    @Published var packsPath: [UUID] = []

    func open(_ items: [ImportItem], packName: String? = nil, newPack: Bool = false) {
        guard !items.isEmpty else { return }
        if items.count == 1 && !newPack {
            editorItem = items[0]
        } else {
            let animated = items.contains { item in
                let kind = MediaDecoder.sniff(item.fileURL)
                return kind == .video || kind == .gif || (kind == .webp && WebPCodec.isAnimated(fileURL: item.fileURL))
            }
            batchRequest = BatchRequest(items: items, suggestedPackName: packName, suggestedAnimated: animated, newPack: newPack)
        }
    }

    /// Opens items after a short delay, so that a sheet being dismissed has time to go away.
    func openDelayed(_ items: [ImportItem], packName: String? = nil) {
        Task {
            try? await Task.sleep(nanoseconds: 450_000_000)
            open(items, packName: packName)
        }
    }

    /// `newPack`: the batch import starts on a new pack, even for a single item.
    func download(_ medias: [RemoteMedia], packName: String? = nil, newPack: Bool = false) async {
        guard !medias.isEmpty else { return }
        var items: [ImportItem] = []
        var failures: [String] = []
        for (index, media) in medias.enumerated() {
            busyMessage = medias.count == 1 ? "Download…" : "Download \(index + 1)/\(medias.count)…"
            do {
                let file = try await Downloader.download(media)
                items.append(ImportItem(fileURL: file, sourceURL: media.pageURL ?? media.url.absoluteString, name: media.title))
            } catch {
                failures.append("\(media.title ?? media.url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        busyMessage = nil
        if items.isEmpty {
            alertMessage = "Download non riuscito.\n" + failures.prefix(5).joined(separator: "\n")
            return
        }
        if !failures.isEmpty {
            alertMessage = "\(failures.count) elementi non scaricati.\n" + failures.prefix(5).joined(separator: "\n")
        }
        open(items, packName: packName, newPack: newPack)
    }

    /// Downloads the original file (video, GIF or picture) into Photos, unchanged.
    func saveToGallery(_ media: RemoteMedia) async {
        busyMessage = "Download…"
        defer { busyMessage = nil }
        do {
            let file = try await Downloader.download(media)
            defer { try? FileManager.default.removeItem(at: file) }
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                throw AppError("Permesso negato: consenti l'accesso a Foto in Impostazioni → StickerLab.")
            }
            let isVideo = MediaDecoder.sniff(file) == .video
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: isVideo ? .video : .photo, fileURL: file, options: nil)
            }
            toast = isVideo ? "Video salvato in Galleria" : "Salvato in Galleria"
        } catch {
            alertMessage = "Salvataggio in Galleria non riuscito.\n\(error.localizedDescription)"
        }
    }

    /// Long-press "quick save": download, convert with default framing and add to a pack, no editor.
    /// `packID == nil` (or a full pack) creates a new pack named `newPackName`.
    func quickSave(_ media: RemoteMedia, to packID: UUID?, newPackName: String, store: PackStore) async {
        busyMessage = "Salvataggio…"
        defer { busyMessage = nil }
        do {
            let file = try await Downloader.download(media)
            let item = ImportItem(fileURL: file, sourceURL: media.pageURL ?? media.url.absoluteString, name: media.title)

            var target = packID.flatMap { store.pack(id: $0) }
            if target == nil || target?.isFull == true {
                let kind = MediaDecoder.sniff(file)
                let animated = media.kind == .animated || media.kind == .gif || media.kind == .video
                    || kind == .gif || kind == .video || (kind == .webp && WebPCodec.isAnimated(fileURL: file))
                let publisher = UserDefaults.standard.string(forKey: "defaultPublisher") ?? ""
                target = store.createPack(name: newPackName, publisher: publisher, animated: animated)
            }
            guard let pack = target else { return }

            let data = try await StickerPipeline.makeFullLengthSticker(from: item, animated: pack.animated)
            let emojis = EmojiParser.parse(UserDefaults.standard.string(forKey: "defaultEmoji") ?? "😀")
            // A video's sound stays with the sticker (heard in the app, used for WhatsApp's sticker with sound).
            var sound: URL?
            if pack.animated, MediaDecoder.sniff(file) == .video {
                sound = try? await StickerAudio.clip(file, start: 0, duration: StickerAudio.maxDuration)
            }
            try store.addSticker(data: data, animated: pack.animated, emojis: emojis, source: item.sourceURL, audio: sound, to: pack.id)
            preferredPackID = pack.id
            let count = store.pack(id: pack.id)?.stickers.count ?? 0
            toast = "Salvato in \(pack.name) (\(count)/\(StickerPack.maxStickers))\(sound == nil ? "" : " · con audio")"
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func handleOpenURL(_ url: URL, store: PackStore) {
        if url.scheme?.lowercased() == "stickerlab" {
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            if let link = components?.queryItems?.first(where: { $0.name == "url" || $0.name == "link" })?.value {
                selectedTab = .importer
                pendingLink = link
            }
            return
        }
        if url.isFileURL {
            importBackup(url, store: store)
        }
    }

    /// Imports from "Open in…" / share: copy first (the original may be security-scoped or in Inbox).
    func importBackup(_ url: URL, store: PackStore) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let copy = try? BackupManager.copyToTemporary(url) else {
            alertMessage = "Impossibile leggere il file."
            return
        }
        if url.path.contains("/Inbox/") { try? FileManager.default.removeItem(at: url) }
        importBackups([copy], store: store)
    }

    /// Runs after a short delay so the document picker has closed and the result alert is shown.
    func importBackups(_ urls: [URL], store: PackStore) {
        Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            busyMessage = "Importazione backup…"
            var imported = 0
            var errors: [String] = []
            for url in urls {
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                logImport("Importazione archivio (\(formatBytes(size)))")
                do {
                    let count = try await BackupManager.importArchive(at: url, into: store) { [weak self] step in
                        self?.logImport(step)
                    }
                    imported += count
                    logImport("✓ Importati \(count) pacchetti")
                } catch {
                    logImport("✗ \(error.localizedDescription)")
                    errors.append(error.localizedDescription)
                }
                try? FileManager.default.removeItem(at: url)
            }
            busyMessage = nil
            if imported > 0 {
                selectedTab = .packs
                packsPath = []
            }
            var message = imported == 1 ? "Importato 1 pacchetto." : "Importati \(imported) pacchetti."
            if !errors.isEmpty {
                let prefix = imported > 0 ? message + "\n\n" : "Importazione non riuscita.\n\n"
                message = prefix + errors.joined(separator: "\n")
            }
            alertMessage = message
        }
    }
}

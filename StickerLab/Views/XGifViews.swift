import AVFoundation
import SwiftUI
import WebKit

/// MP4 that loops like a GIF (muted unless `sound`).
struct LoopingVideo: UIViewRepresentable {
    let url: URL
    var sound = false

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        private var playerLayer: AVPlayerLayer? { layer as? AVPlayerLayer }
        private let player = AVQueuePlayer()
        private var looper: AVPlayerLooper?
        private var url: URL?

        func show(_ newURL: URL, sound: Bool) {
            player.isMuted = !sound
            guard newURL != url else { return }
            url = newURL
            if sound {
                try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
                try? AVAudioSession.sharedInstance().setActive(true)
            }
            player.preventsDisplaySleepDuringVideoPlayback = false
            looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: newURL))
            playerLayer?.player = player
            playerLayer?.videoGravity = .resizeAspect
            player.play()
        }

        func stop() {
            player.pause()
            looper?.disableLooping()
            looper = nil
            player.removeAllItems()
            playerLayer?.player = nil
            url = nil
        }
    }

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.isUserInteractionEnabled = false
        view.show(url, sound: sound)
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) { view.show(url, sound: sound) }

    static func dismantleUIView(_ view: PlayerView, coordinator: ()) { view.stop() }
}

/// Still thumbnail with the GIF playing on top, only while on screen.
/// Videos stay still in the grid (long and heavy) and play, with their sound, in the long-press preview.
struct XGifPreview: View {
    let emote: EmoteItem
    var play = false
    @State private var visible = false

    var body: some View {
        ZStack {
            RemoteAnimatedImage(url: emote.previewURL, placeholderSymbol: "play.rectangle.fill")
            if visible && (play || emote.videoDuration == nil) {
                LoopingVideo(url: emote.remote.url, sound: play && emote.videoDuration != nil)
            }
        }
        .onAppear { visible = true }
        .onDisappear { visible = false }
    }
}

/// X's own login page. The password goes to X only: the app just keeps the session cookie.
struct XLoginView: View {
    let onLogin: () -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = BrowserModel()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text("Entra con nome utente e password: il pulsante Google qui non funziona. La password va solo a X.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(10)
                WebViewContainer(webView: model.webView)
            }
            .appBackground()
            .navigationTitle("Accedi a X")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Chiudi") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { if model.isLoading { ProgressView() } }
            }
        }
        .task {
            model.load(URL(string: "https://x.com/i/flow/login")!)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                if await XGifSearch.isLoggedIn() {
                    dismiss()
                    onLogin()
                    return
                }
            }
        }
    }
}

import SwiftUI

/// Emote tab: 7TV, FrankerFaceZ, GIPHY and X GIFs, with categories, search, multi-select and long-press quick save.
struct EmoteBrowserView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var store: PackStore

    @State private var source: EmoteSource = .sevenTV
    @State private var category: BrowseCategory = .top
    @State private var filter: SevenTVAPI.Filter = .all
    @State private var query = ""
    @State private var activeQuery = ""
    @State private var emotes: [EmoteItem] = []
    @State private var page = 1
    @State private var hasMore = false
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var notice: String?
    @State private var selecting = false
    @State private var selected: [EmoteItem] = []
    /// Identifies the current list: answers for an older one are dropped.
    @State private var requestID = 0
    @State private var needsXLogin = false
    @State private var showXLogin = false

    private var packName: String {
        activeQuery.isEmpty ? "\(source.label) \(category.label)" : activeQuery
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                Picker("Fonte", selection: $source) {
                    ForEach(EmoteSource.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                categoryBar
                if source.isGiphy {
                    Text("Powered by GIPHY")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }

            if let notice {
                Label(notice, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(12)
                    .glassCard(cornerRadius: 18, tint: .orange)
                    .padding(.horizontal)
            }

            if let errorMessage, emotes.isEmpty {
                VStack(spacing: 12) {
                    Text(errorMessage).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    HStack {
                        Button("Riprova") { Task { await reload() } }.glassButton()
                        if source.isGiphy && !GiphyAPI.isConfigured {
                            Button("Impostazioni") { app.selectedTab = .settings }.glassButton(prominent: true)
                        }
                        if source == .x && needsXLogin {
                            Button("Accedi a X") { showXLogin = true }.glassButton(prominent: true)
                        }
                    }
                }
                .padding(32)
                .glassCard(cornerRadius: 28)
                .padding()
            } else if !loading && emotes.isEmpty {
                Text(source == .x ? "Nessuna GIF o video trovato.\n\(XGifSearch.shared.report)" : "Nessuna emote trovata.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary).padding(32)
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: source == .x ? 150 : 96), spacing: 12)], spacing: 16) {
                ForEach(emotes) { emote in
                    EmoteCell(emote: emote, selected: selected.contains(emote))
                        .onTapGesture { tap(emote) }
                        .contextMenu {
                            QuickSaveMenu(media: emote.remote, newPackName: packName, store: store, app: app)
                        } preview: {
                            Group {
                                if emote.remote.kind == .video {
                                    XGifPreview(emote: emote, play: true)
                                } else {
                                    RemoteAnimatedImage(url: emote.previewURL)
                                }
                            }
                            .frame(width: 220, height: 220)
                            .padding()
                        }
                        .onAppear {
                            if emote.id == emotes.last?.id { Task { await loadMore() } }
                        }
                }
            }
            .padding(.horizontal)
            .padding(.bottom)
            if loading { ProgressView().padding() }
        }
        .appBackground()
        .background(alignment: .top) {
            // X's search page has to be on screen to load: it stays behind the black background.
            if source == .x {
                WebViewContainer(webView: XGifSearch.shared.webView)
                    .frame(width: 390, height: 1200)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .sheet(isPresented: $showXLogin) {
            XLoginView { Task { await reload() } }
        }
        .keyboardDismissButton()
        .navigationTitle(activeQuery.isEmpty ? "Emote · \(category.label)" : "Emote · \(activeQuery)")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: source == .x ? "Cerca GIF e video su X" : "Cerca emote")
        .onSubmit(of: .search) { Task { await reload() } }
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Menu {
                    Picker("Tipo", selection: $filter) {
                        ForEach(SevenTVAPI.Filter.allCases) { option in Text(option.label).tag(option) }
                    }
                } label: {
                    Image(systemName: filter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(selecting ? "Fine" : "Seleziona") {
                    selecting.toggle()
                    if !selecting { selected = [] }
                }
            }
            ToolbarItem(placement: .bottomBar) {
                if selecting {
                    Button {
                        let picks = selected
                        selecting = false
                        selected = []
                        let name = packName
                        Task { await app.download(picks.map(\.remote), packName: name) }
                    } label: {
                        Text(selected.isEmpty ? "Tocca le emote da importare" : "Importa \(selected.count) emote").bold()
                    }
                    .disabled(selected.isEmpty)
                }
            }
        }
        .onChange(of: source) { newSource in
            if newSource.categories.contains(category) {
                Task { await reload() }
            } else {
                category = newSource.categories[0] // reloads
            }
        }
        .onChange(of: filter) { _ in Task { await reload() } }
        .onChange(of: category) { _ in Task { await reload() } }
        .onChange(of: query) { value in
            if value.isEmpty && !activeQuery.isEmpty { Task { await reload() } }
        }
        .task {
            if emotes.isEmpty { await reload() }
        }
    }

    private var categoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(source.categories) { item in
                        Button {
                            category = item
                        } label: {
                            Label(item.label, systemImage: item.symbol)
                                .font(.subheadline.weight(category == item ? .semibold : .regular))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .foregroundStyle(category == item ? Color.white : Color.primary)
                                .glassCapsule(tint: category == item ? .accentColor : nil, interactive: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 4)
            }
        }
        .opacity(activeQuery.isEmpty ? 1 : 0.5)
    }

    private func tap(_ emote: EmoteItem) {
        if selecting {
            if let index = selected.firstIndex(of: emote) {
                selected.remove(at: index)
            } else if selected.count < 120 {
                selected.append(emote)
            }
        } else {
            Task { await app.download([emote.remote], packName: nil) }
        }
    }

    private func reload() async {
        // X's categories depend on the server being set up (Settings can change it meanwhile).
        if !source.categories.contains(category) {
            category = source.categories[0] // reloads
            return
        }
        activeQuery = query.trimmed
        page = 1
        emotes = []
        hasMore = false
        notice = nil
        errorMessage = nil
        needsXLogin = false
        requestID += 1
        await fetch()
    }

    private func loadMore() async {
        guard !loading, hasMore else { return }
        page += 1
        await fetch()
    }

    /// Your X server (Impostazioni → Server X). nil when it cannot be reached
    /// (e.g. away from home without Tailscale): the app then asks X itself.
    private func relayed(source: String?) async throws -> (emotes: [EmoteItem], hasMore: Bool)? {
        do {
            if let source { return try await XRelay.timeline(source: source, page: page) }
            return try await XRelay.search(activeQuery, page: page, latest: false)
        } catch let error as URLError where error.code != .cancelled {
            notice = "Server X non raggiungibile: uso X direttamente (più lento)."
            return nil
        }
    }

    private func applyFilter(_ list: [EmoteItem]) -> [EmoteItem] {
        switch filter {
        case .all: return list
        case .animated: return list.filter(\.animated)
        case .still: return list.filter { !$0.animated }
        }
    }

    private func fetch() async {
        let id = requestID
        loading = true
        defer { if id == requestID { loading = false } }
        let requestedSource = source
        do {
            var result: [EmoteItem]
            let more: Bool
            switch requestedSource {
            case .sevenTV:
                let searchCategory: SevenTVAPI.Category = activeQuery.isEmpty ? category.sevenTV : .top
                let response = try await SevenTVAPI.search(activeQuery, page: page, category: searchCategory, filter: filter)
                result = response.emotes.map(\.item)
                more = emotes.count + result.count < response.total && !result.isEmpty
            case .ffz:
                let ffzCategory: BrowseCategory = activeQuery.isEmpty ? category : .top
                // Show the cached list right away; the network answer replaces it when it arrives.
                if page == 1, emotes.isEmpty,
                   let cached = FrankerFaceZAPI.cachedSearch(activeQuery, page: 1, category: ffzCategory) {
                    emotes = applyFilter(cached.emotes)
                    hasMore = cached.hasMore
                    if cached.age < 6 * 3600 { return }
                }
                let response = try await FrankerFaceZAPI.search(activeQuery, page: page, category: ffzCategory)
                result = applyFilter(response.emotes)
                more = response.hasMore
                if page == 1, id == requestID { emotes = [] }
            case .giphyGifs, .giphyStickers:
                let response = try await GiphyAPI.search(activeQuery, page: page, stickers: requestedSource == .giphyStickers)
                result = response.emotes
                more = response.hasMore
            case .x:
                let response: (emotes: [EmoteItem], hasMore: Bool)
                let xSource = activeQuery.isEmpty ? category.xRelaySource : nil
                if XRelay.isConfigured, let fromServer = try await relayed(source: xSource) {
                    response = fromServer
                } else if xSource == nil {
                    response = try await XGifSearch.shared.search(activeQuery, page: page, latest: false)
                } else if category == .xTimeline {
                    response = try await XGifSearch.shared.timeline(tab: BrowseCategory.xTimelineName, page: page)
                } else {
                    throw AppError("Feed e Cronologia arrivano dal tuo server X, che ora non risponde. Intanto prova \"\(BrowseCategory.xTimelineName)\".")
                }
                result = response.emotes
                more = response.hasMore
            }
            guard id == requestID else { return }
            hasMore = more
            let existing = Set(emotes.map(\.id))
            emotes.append(contentsOf: result.filter { !existing.contains($0.id) })
            errorMessage = nil
        } catch {
            guard id == requestID, !(error is CancellationError) else { return }
            needsXLogin = error is XGifError
            // 7TV's search sometimes fails on their side (LOAD_ERROR) while sets still work.
            if requestedSource == .sevenTV, page == 1,
               let global = try? await SevenTVAPI.setEmotes(id: "global"), !global.emotes.isEmpty {
                guard id == requestID else { return }
                emotes = applyFilter(global.emotes.map(\.item))
                hasMore = false
                notice = "La ricerca di 7TV è momentaneamente fuori servizio (problema dei loro server). Intanto ecco le emote globali; prova anche FrankerFaceZ."
                errorMessage = nil
            } else {
                errorMessage = requestedSource == .x
                    ? error.localizedDescription
                    : "Impossibile caricare le emote.\n\(error.localizedDescription)"
            }
        }
    }
}

struct EmoteCell: View {
    let emote: EmoteItem
    let selected: Bool

    var body: some View {
        VStack(spacing: 4) {
            preview
                .padding(12)
                .aspectRatio(1, contentMode: .fit)
                .glassCard(cornerRadius: 22, tint: selected ? .accentColor : nil, interactive: true)
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(selected ? Color.accentColor : Color.clear, lineWidth: 2.5))
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, Color.accentColor).padding(4)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if let seconds = emote.videoDuration {
                        Label(Self.time(seconds), systemImage: "play.fill")
                            .font(.caption2.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.6), in: Capsule())
                            .padding(8)
                    }
                }
            Text(emote.name).font(.caption2).lineLimit(1)
        }
    }

    static func time(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    @ViewBuilder
    private var preview: some View {
        if emote.remote.kind == .video {
            XGifPreview(emote: emote)
        } else {
            RemoteAnimatedImage(url: emote.previewURL)
        }
    }
}

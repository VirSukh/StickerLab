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
    /// Kept while switching source and category, so one pack can mix 7TV, FFZ, GIPHY and X.
    @State private var picks: [Pick] = []
    /// Identifies the current list: answers for an older one are dropped.
    @State private var requestID = 0
    @State private var needsXLogin = false
    @State private var showXLogin = false
    /// The X server found nothing for this search: it goes on in the app, on X itself.
    @State private var xSearchInApp = false

    struct Pick: Equatable {
        let emote: EmoteItem
        let source: EmoteSource
        /// Name suggested for the pack, from the list it was picked in.
        let listName: String
    }
    private static let maxPicks = 120

    private var packName: String {
        activeQuery.isEmpty ? "\(source.label) \(category.label)" : activeQuery
    }

    private func isPicked(_ emote: EmoteItem) -> Bool { picks.contains { $0.emote.id == emote.id } }

    /// One list: its name; one source: the source; else a mixed pack.
    private var picksPackName: String {
        let lists = Set(picks.map(\.listName))
        if lists.count == 1, let name = lists.first { return name }
        let sources = Set(picks.map(\.source))
        if sources.count == 1, let only = sources.first { return only.label }
        return "Emote mix"
    }

    private var picksSummary: String {
        EmoteSource.allCases.compactMap { item -> String? in
            let count = picks.filter { $0.source == item }.count
            return count == 0 ? nil : "\(item.label) \(count)"
        }.joined(separator: " · ")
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
                    EmoteCell(emote: emote, selected: isPicked(emote))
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
                Button {
                    withAnimation(.spring(response: 0.3)) {
                        selecting.toggle()
                        if !selecting { picks = [] }
                    }
                } label: {
                    Text(selecting ? "Annulla" : "Seleziona")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting { selectionBar.transition(.move(edge: .bottom).combined(with: .opacity)) }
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

    /// Always visible while selecting (a bottom toolbar can hide behind the tab bar).
    private var selectionBar: some View {
        VStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(picks.isEmpty ? "Tocca per selezionare" : "\(picks.count) selezionati")
                        .font(.subheadline.weight(.semibold))
                    Text(picks.isEmpty ? "Puoi cambiare fonte e categoria: la selezione resta" : picksSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Menu {
                    Button {
                        selectAllVisible()
                    } label: {
                        Label("Seleziona tutti quelli visibili", systemImage: "checkmark.circle.badge.plus")
                    }
                    .disabled(emotes.isEmpty || picks.count >= Self.maxPicks)
                    Button {
                        picks.removeAll { pick in emotes.contains { $0.id == pick.emote.id } }
                    } label: {
                        Label("Deseleziona questa lista", systemImage: "minus.circle")
                    }
                    Button(role: .destructive) {
                        picks = []
                    } label: {
                        Label("Svuota selezione", systemImage: "xmark.circle")
                    }
                    .disabled(picks.isEmpty)
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3)
                }
            }
            Button {
                createPack()
            } label: {
                Label(
                    picks.isEmpty ? "Crea pacchetto" : "Crea pacchetto con \(picks.count)",
                    systemImage: "plus.square.on.square"
                )
                .bold()
                .frame(maxWidth: .infinity)
            }
            .glassButton(prominent: true)
            .disabled(picks.isEmpty)
            if picks.count > StickerPack.maxStickers {
                Text("Oltre \(StickerPack.maxStickers) sticker vengono creati più pacchetti.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .glassCard(cornerRadius: 24)
        .padding(.horizontal)
        .padding(.bottom, 6)
    }

    private func selectAllVisible() {
        for emote in emotes where !isPicked(emote) {
            guard picks.count < Self.maxPicks else { break }
            picks.append(Pick(emote: emote, source: source, listName: packName))
        }
    }

    /// Downloads the picks and opens the batch import on a new pack.
    private func createPack() {
        let medias = picks.map(\.emote.remote)
        let name = picksPackName
        withAnimation { selecting = false }
        picks = []
        Task { await app.download(medias, packName: name, newPack: true) }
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
            if let index = picks.firstIndex(where: { $0.emote.id == emote.id }) {
                picks.remove(at: index)
            } else if picks.count < Self.maxPicks {
                picks.append(Pick(emote: emote, source: source, listName: packName))
            } else {
                app.toast = "Massimo \(Self.maxPicks) alla volta"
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
        xSearchInApp = false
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
                var fromServer: (emotes: [EmoteItem], hasMore: Bool)?
                if XRelay.isConfigured, !(xSource == nil && xSearchInApp) {
                    if xSource == nil {
                        // Search: when the server finds nothing or fails, the app asks X itself.
                        do {
                            fromServer = try await relayed(source: nil)
                        } catch let error where !(error is CancellationError) && page == 1 {
                            guard id == requestID else { return }
                            notice = "Server X: \(error.localizedDescription) Cerco direttamente su X."
                        }
                        guard id == requestID else { return }
                        if page == 1, fromServer?.emotes.isEmpty == true {
                            notice = "Il server X non ha trovato niente: cerco direttamente su X."
                            fromServer = nil
                        }
                        if page == 1, fromServer == nil { xSearchInApp = true }
                    } else {
                        fromServer = try await relayed(source: xSource)
                    }
                }
                if let fromServer {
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

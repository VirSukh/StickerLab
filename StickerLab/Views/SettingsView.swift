import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: PackStore
    @EnvironmentObject private var app: AppState
    @AppStorage("defaultPublisher") private var defaultPublisher = ""
    @AppStorage("defaultEmoji") private var defaultEmoji = "😀"
    @AppStorage(CobaltClient.urlKey) private var cobaltURL = ""
    @AppStorage(CobaltClient.apiKeyKey) private var cobaltKey = ""
    @AppStorage(GiphyAPI.keyKey) private var giphyKey = ""
    @AppStorage(BrowseCategory.xTimelineKey) private var xTimelineTab = ""
    @AppStorage(XRelay.urlKey) private var xRelayURL = ""
    @AppStorage(XRelay.remoteURLKey) private var xRelayRemoteURL = ""
    @AppStorage(XRelay.tokenKey) private var xRelayToken = ""
    @State private var relayStatus: String?
    @State private var relayBusy = false

    @State private var showWhatsNew = false
    @State private var testResult: String?
    @State private var testing = false
    @State private var xLoggedIn = false
    @State private var showXLogin = false

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    var body: some View {
        Form {
            Section("Predefiniti") {
                TextField("Autore dei pacchetti", text: $defaultPublisher)
                TextField("Emoji predefinita", text: $defaultEmoji)
            }
            .glassRows()

            Section {
                HStack {
                    TextField("https://…trycloudflare.com/", text: $cobaltURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button {
                        if let text = UIPasteboard.general.string?.trimmed, !text.isEmpty {
                            cobaltURL = text
                            testResult = nil
                        }
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                    }
                    .buttonStyle(.borderless)
                }
                SecureField("API key (facoltativa)", text: $cobaltKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button {
                    Task { await test() }
                } label: {
                    HStack {
                        Text("Prova connessione")
                        if testing { Spacer(); ProgressView() }
                    }
                }
                .disabled(cobaltURL.trimmed.isEmpty || testing)
                if let testResult {
                    Text(testResult).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("Server cobalt (facoltativo)")
            } footer: {
                Text("Con un tuo server cobalt l'app estrae media anche da Instagram, TikTok, Reddit, Tumblr e altri. Pinterest, X e 7TV funzionano anche senza.")
            }
            .glassRows()

            Section {
                Label("Nell'app (Instagram, TikTok, Pinterest, Safari…) tocca Condividi", systemImage: "square.and.arrow.up")
                Label("Scorri le app e scegli StickerLab", systemImage: "app.badge")
                Label("Se non c'è: tocca Altro e attiva StickerLab", systemImage: "plus.circle")
            } header: {
                Text("Condividi da altre app")
            } footer: {
                Text("StickerLab si apre ed estrae il media in automatico.")
            }
            .font(.subheadline)
            .glassRows()

            Section {
                HStack {
                    SecureField("Chiave API GIPHY", text: $giphyKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button {
                        if let text = UIPasteboard.general.string?.trimmed, !text.isEmpty { giphyKey = text }
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                    }
                    .buttonStyle(.borderless)
                }
                Link(destination: URL(string: "https://developers.giphy.com/dashboard/")!) {
                    Label("Crea una chiave gratuita", systemImage: "arrow.up.right.square")
                }
            } header: {
                Text("GIPHY")
            } footer: {
                Text("Serve per le fonti GIF e Sticker nella scheda Emote. Sul sito: Create an App → API → copia la API Key.")
            }
            .glassRows()

            Section {
                if xLoggedIn {
                    Button(role: .destructive) {
                        Task {
                            await XGifSearch.logOut()
                            xLoggedIn = await XGifSearch.isLoggedIn()
                        }
                    } label: {
                        Label("Esci da X", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                } else {
                    Button { showXLogin = true } label: {
                        Label("Accedi a X", systemImage: "person.crop.circle")
                    }
                }
                LabeledContent("Scheda della Home") {
                    TextField("Memes", text: $xTimelineTab)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                }
                TextField("Server X a casa (es. 192.168.0.10:8787)", text: $xRelayURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Server X fuori casa (es. Tailscale 100.x.x.x:8787)", text: $xRelayRemoteURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Chiave del server X", text: $xRelayToken)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button {
                    Task { await sendRelaySession() }
                } label: {
                    Label("Collega il server alla sessione di X", systemImage: "server.rack")
                }
                .disabled(!XRelay.isConfigured || !xLoggedIn || relayBusy)
                Button {
                    Task { await checkRelay() }
                } label: {
                    Label("Stato del server X", systemImage: "waveform.path.ecg")
                }
                .disabled(!XRelay.isConfigured || relayBusy)
                if let relayStatus {
                    Text(relayStatus).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("X")
            } footer: {
                Text("Server X (facoltativo): con x-relay sul tuo server le GIF e i video della scheda arrivano già pronti e la ricerca è più veloce. L'app prova prima l'indirizzo di casa e, se non risponde in 2-3 secondi, quello fuori casa (Tailscale). Dopo l'accesso a X tocca «Collega il server». Serve per la fonte X nella scheda Emote. L'app usa il tuo account per cercare: X vieta le raccolte automatiche e potrebbe limitarlo, quindi meglio un account secondario. «Scheda della Home» è il nome di una scheda fissata nella tua Home di X (una lista, una community o un feed): le sue GIF e i suoi video compaiono nell'ultima categoria della fonte X.")
            }
            .glassRows()

            Section {
                if app.importLog.isEmpty {
                    Text("Ancora nessuna importazione in questa sessione.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(app.importLog.prefix(25).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(line.contains("✗") ? .red : .primary)
                    }
                    Button {
                        UIPasteboard.general.string = app.importLog.joined(separator: "\n")
                    } label: {
                        Label("Copia registro", systemImage: "doc.on.doc")
                    }
                }
            } header: {
                Text("Registro importazione")
            } footer: {
                Text("Se un'importazione non funziona, fai uno screenshot di questa sezione.")
            }
            .glassRows()

            Section("Informazioni") {
                LabeledContent("Versione", value: version)
                Button {
                    showWhatsNew = true
                } label: {
                    Label("Novità", systemImage: "sparkles")
                }
                LabeledContent("Pacchetti", value: "\(store.packs.count)")
                LabeledContent("Sticker", value: "\(store.packs.reduce(0) { $0 + $1.stickers.count })")
                LabeledContent("WhatsApp", value: WhatsAppExporter.isWhatsAppInstalled ? "Installato"
                    : WhatsAppExporter.isHosted ? "Non verificabile qui" : "Non trovato")
            }
            .glassRows()
        }
        .appBackground()
        .keyboardDismissButton()
        .navigationTitle("Impostazioni")
        .sheet(isPresented: $showWhatsNew) { WhatsNewView() }
        .sheet(isPresented: $showXLogin) { XLoginView { xLoggedIn = true } }
        .onAppear { Task { xLoggedIn = await XGifSearch.isLoggedIn() } }
    }

    private func sendRelaySession() async {
        relayBusy = true
        defer { relayBusy = false }
        do {
            try await XRelay.sendSession(tab: BrowseCategory.xTimelineName)
            relayStatus = "Collegato: il server scarica la scheda \"\(BrowseCategory.xTimelineName)\" (un minuto circa)."
        } catch {
            relayStatus = "Errore: \(error.localizedDescription)"
        }
    }

    private func checkRelay() async {
        relayBusy = true
        defer { relayBusy = false }
        do {
            let status = try await XRelay.status()
            var text = "Connesso tramite \(XRelay.activeLabel)\n"
            text += status.loggedIn ? "Sessione di X: ok" : "Sessione di X: manca (tocca «Collega il server»)"
            text += " · \(status.items) GIF e video pronti"
            if status.refreshing { text += " · aggiornamento in corso" }
            if !status.error.isEmpty { text += "\nUltimo errore:\(status.error)" }
            relayStatus = text
        } catch {
            relayStatus = "Errore: \(error.localizedDescription)"
        }
    }

    private func test() async {
        testing = true
        defer { testing = false }
        do {
            testResult = try await CobaltClient.testConnection()
        } catch {
            testResult = "Errore: \(error.localizedDescription)"
        }
    }
}

import Foundation
import WebKit

/// Client for x-relay (server/x-relay), a small service on your own server that keeps
/// the GIFs and videos of the pinned X tab ready and downloaded: the list opens at once
/// and the files come from your network instead of X.
enum XRelay {
    /// Home address (local network), tried first.
    static let urlKey = "xRelayURL"
    /// Address away from home (e.g. Tailscale), tried when the first does not answer.
    static let remoteURLKey = "xRelayRemoteURL"
    static let tokenKey = "xRelayToken"

    private static func address(_ key: String) -> URL? {
        var text = UserDefaults.standard.string(forKey: key)?.trimmed ?? ""
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "http://" + text }
        if text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text), url.host != nil else { return nil }
        return url
    }

    static var candidates: [URL] {
        var list: [URL] = []
        for key in [urlKey, remoteURLKey] {
            if let url = address(key), !list.contains(url) { list.append(url) }
        }
        return list
    }

    /// Address that answered last; checked again after a minute or on a network error.
    private static var active: (url: URL, checked: Date)?

    static var baseURL: URL? { active?.url ?? candidates.first }
    static var token: String { UserDefaults.standard.string(forKey: tokenKey)?.trimmed ?? "" }
    static var isConfigured: Bool { !candidates.isEmpty && !token.isEmpty }

    /// Picks the first address that answers within a couple of seconds.
    private static func resolveAddress(force: Bool = false) async throws {
        if !force, let active, Date().timeIntervalSince(active.checked) < 60, candidates.contains(active.url) { return }
        let list = candidates
        guard !list.isEmpty else { throw AppError("Indirizzo del server X non valido.") }
        for url in list {
            var probe = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: list.count > 1 ? 2.5 : 8)
            probe.httpMethod = "GET"
            if (try? await (list.count > 1 ? probeSession : session).data(for: probe)) != nil {
                active = (url, Date())
                return
            }
        }
        active = nil
        throw URLError(.cannotConnectToHost)
    }

    /// Runs a request on the answering address; on a network error picks the address again once.
    private static func call<T: Decodable>(_ make: () throws -> URLRequest, as type: T.Type) async throws -> T {
        try await resolveAddress()
        do {
            return try await send(try make(), as: type)
        } catch let error as URLError where error.code != .cancelled {
            try await resolveAddress(force: true)
            return try await send(try make(), as: type)
        }
    }

    private struct Item: Decodable {
        let id: String
        let kind: String
        let text: String?
        let page: String?
        let ms: Double?
        let mp4: String
        let thumb: String
    }

    private struct Page: Decodable {
        let items: [Item]
        let hasMore: Bool
        let error: String?
    }

    struct Status: Decodable {
        let loggedIn: Bool
        let tab: String?
        let items: Int
        let refreshing: Bool
        let error: String
    }

    private struct ErrorBody: Decodable { let error: String }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        // Long: "more" waits while the server scrolls X (up to a couple of minutes).
        configuration.timeoutIntervalForRequest = 180
        configuration.timeoutIntervalForResource = 240
        return URLSession(configuration: configuration)
    }()

    /// Short timeout: an address that does not answer at once is skipped.
    private static let probeSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2.5
        configuration.timeoutIntervalForResource = 4
        return URLSession(configuration: configuration)
    }()

    private static func request(_ path: String, query: [URLQueryItem] = [], method: String = "GET") throws -> URLRequest {
        guard let base = baseURL else { throw AppError("Indirizzo del server X non valido.") }
        var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }

    private static func send<T: Decodable>(_ request: URLRequest, as type: T.Type) async throws -> T {
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let message = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error
            throw AppError(message ?? "Il server X ha risposto con l'errore \(status).")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    static let pageSize = 60

    /// One source of the server: "For you", the pinned tab or "History".
    static func timeline(source: String, page: Int) async throws -> (emotes: [EmoteItem], hasMore: Bool) {
        let query = [
            URLQueryItem(name: "source", value: source),
            URLQueryItem(name: "offset", value: String((page - 1) * pageSize)),
            URLQueryItem(name: "limit", value: String(pageSize)),
        ]
        let result = try await call({ try request("api/timeline", query: query) }, as: Page.self)
        if result.items.isEmpty, page == 1, let error = result.error, !error.isEmpty {
            throw AppError("Server X: \(error)")
        }
        // End of what the server has: it scrolls X further (older posts) and the page is asked again.
        if result.items.isEmpty, page > 1 {
            struct More: Decodable { let added: Int }
            let more = try await call({
                let post = try request("api/more", method: "POST")
                return post
            }, as: More.self)
            if more.added > 0 {
                let again = try await call({ try request("api/timeline", query: query) }, as: Page.self)
                // Other sources may have grown instead of this one: stop when nothing new is here.
                return (again.items.compactMap(emote), !again.items.isEmpty)
            }
            return ([], false)
        }
        // While pages have items, the grid asks for the next one (which may load more from X).
        return (result.items.compactMap(emote), !result.items.isEmpty)
    }

    static func search(_ text: String, page: Int, latest: Bool) async throws -> (emotes: [EmoteItem], hasMore: Bool) {
        let result = try await call({
            try request("api/search", query: [
                URLQueryItem(name: "q", value: text.trimmed),
                URLQueryItem(name: "latest", value: latest ? "1" : "0"),
                URLQueryItem(name: "page", value: String(page)),
            ])
        }, as: Page.self)
        if result.items.isEmpty, page == 1, let error = result.error, !error.isEmpty {
            throw AppError(error)
        }
        return (result.items.compactMap(emote), result.hasMore)
    }

    static func status() async throws -> Status {
        try await call({ try request("api/status") }, as: Status.self)
    }

    /// Address in use ("casa" or "fuori casa"), for Settings.
    static var activeLabel: String {
        guard let url = active?.url else { return "" }
        return address(urlKey) == url ? "rete di casa" : "indirizzo fuori casa"
    }

    /// Sends the X session of the app (its cookies) to the server, with the tab to follow.
    static func sendSession(tab: String) async throws {
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies().filter { cookie in
            ["x.com", "twitter.com"].contains { cookie.domain == $0 || cookie.domain.hasSuffix("." + $0) }
        }
        guard cookies.contains(where: { $0.name == "auth_token" }) else {
            throw AppError("Prima accedi a X nell'app (qui sopra).")
        }
        let body = try JSONSerialization.data(withJSONObject: [
            "tab": tab,
            "cookies": cookies.map { ["name": $0.name, "value": $0.value, "domain": $0.domain, "path": $0.path] },
        ])
        struct OK: Decodable { let ok: Bool }
        _ = try await call({
            var post = try request("api/session", method: "POST")
            post.httpBody = body
            return post
        }, as: OK.self)
    }

    private static func absolute(_ string: String) -> URL? {
        if string.hasPrefix("http") { return URL(string: string) }
        guard let base = baseURL else { return nil }
        return URL(string: base.absoluteString + (string.hasPrefix("/") ? string : "/" + string))
    }

    /// Files are X's direct links (or the server's copies): the app downloads them itself.
    private static func emote(_ item: Item) -> EmoteItem? {
        guard let url = absolute(item.mp4), let thumb = absolute(item.thumb) else { return nil }
        let isVideo = item.kind == "video"
        let isImage = item.kind == "image"
        let fallback = isVideo ? "Video di X" : isImage ? "Immagine di X" : "GIF di X"
        let title = XGifSearch.cleanTitle(item.text ?? "", fallback: fallback)
        let page = item.page.flatMap { $0.isEmpty ? nil : $0 } ?? "https://x.com/"
        let remote = RemoteMedia(url: url, previewURL: thumb, title: title, kind: isImage ? .image : .video, pageURL: page)
        let duration = isVideo ? (item.ms ?? 0) / 1000 : nil
        return EmoteItem(id: "x-\(item.id)", name: title, animated: !isImage, previewURL: thumb, remote: remote, videoDuration: duration)
    }
}

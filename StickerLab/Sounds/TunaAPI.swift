import Foundation

/// Voicemod Tuna soundboard (https://tuna.voicemod.net/sounds). Public JSON API used by the website:
/// no login, but the `app-*` headers are mandatory.
enum TunaAPI {
    static let base = "https://tuna-api.voicemod.net"
    private static let headers = [
        "app-name": "tuna",
        "app-os": "web",
        "app-version": "1",
        "prefer": "return=usage-data,return=seo",
    ]

    /// Trending sounds (empty query) or search results, 40 per page.
    static func sounds(_ query: String, page: Int) async throws -> (sounds: [SoundItem], hasMore: Bool) {
        var components = URLComponents(string: "\(base)/v2/sounds")!
        var items = [
            URLQueryItem(name: "audio-format", value: "mp3"),
            URLQueryItem(name: "custom", value: "true"),
            URLQueryItem(name: "published", value: "true"),
            URLQueryItem(name: "sort", value: "-trending"),
            URLQueryItem(name: "size", value: "40"),
        ]
        let text = query.trimmed
        if !text.isEmpty { items.append(URLQueryItem(name: "text", value: text)) }
        if page > 1 { items.append(URLQueryItem(name: "page", value: String(page))) }
        components.queryItems = items
        guard let root = try await ResponseCache.fetchJSON(components.url!, maxAge: 3 * 3600, headers: headers) as? [String: Any] else {
            throw AppError("Tuna: risposta non valida.")
        }
        let results = root["items"] as? [[String: Any]] ?? []
        let sounds: [SoundItem] = results.compactMap { item in
            let info = item["publicInfo"] as? [String: Any]
            if info?["sensitiveContent"] as? Bool == true { return nil }
            guard let id = item["id"] as? String,
                  let name = item["name"] as? String,
                  let audio = (item["audio"] as? [String: Any])?["url"] as? String,
                  let url = URL(string: audio) else { return nil }
            return SoundItem(id: "tuna-\(id)", name: name.trimmed, url: url)
        }
        let next = root["next"]
        let hasMore = !results.isEmpty && next != nil && !(next is NSNull)
        return (sounds, hasMore)
    }
}

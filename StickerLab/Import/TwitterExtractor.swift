import Foundation

/// X / Twitter posts through the public FxTwitter API (https://github.com/FixTweet/FxTwitter).
/// Returns direct links to video.twimg.com / pbs.twimg.com: no conversion, no proxy.
/// X "GIFs" are MP4 files and are returned as videos.
enum TwitterExtractor {
    private static let hosts: Set<String> = [
        "x.com", "twitter.com", "mobile.twitter.com", "mobile.x.com",
        "fxtwitter.com", "vxtwitter.com", "fixupx.com", "fixvx.com", "t.co",
    ]

    static func handles(_ url: URL) -> Bool {
        var host = url.host?.lowercased() ?? ""
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return hosts.contains(host)
    }

    static func resolve(_ url: URL) async throws -> [RemoteMedia] {
        var statusID = extractStatusID(from: url.absoluteString)
        if statusID == nil, url.host?.lowercased() == "t.co" {
            // Short link: follow the redirect to the real post.
            // t.co sometimes answers with a meta-refresh page instead of a redirect.
            let (html, finalURL, _) = try await Downloader.fetchText(url)
            statusID = extractStatusID(from: finalURL.absoluteString) ?? extractStatusID(from: html)
        }
        guard let id = statusID else { throw AppError("Non trovo l'ID del post in questo link.") }

        let api = URL(string: "https://api.fxtwitter.com/i/status/\(id)")!
        guard let root = try await Downloader.fetchJSON(api) as? [String: Any] else {
            throw AppError("Risposta non valida da FxTwitter.")
        }
        guard let tweet = root["tweet"] as? [String: Any] else {
            let message = (root["message"] as? String) ?? "post non trovato"
            throw AppError("FxTwitter: \(message).")
        }

        let page = "https://x.com/i/status/\(id)"
        var results = medias(in: tweet, page: page)
        if results.isEmpty, let quote = tweet["quote"] as? [String: Any] {
            results = medias(in: quote, page: page)
        }
        return results
    }

    static func extractStatusID(from text: String) -> String? {
        text.firstRegexMatch(#"/status(?:es)?/(\d{5,})"#)
    }

    private static func medias(in tweet: [String: Any], page: String) -> [RemoteMedia] {
        let media = tweet["media"] as? [String: Any] ?? [:]
        let items = media["all"] as? [[String: Any]]
            ?? ((media["photos"] as? [[String: Any]] ?? []) + (media["videos"] as? [[String: Any]] ?? []))
        let title = (tweet["text"] as? String)?.trimmed

        return items.compactMap { item in
            guard let string = item["url"] as? String, let url = URL(string: string) else { return nil }
            let thumb = (item["thumbnail_url"] as? String).flatMap(URL.init(string:))
            switch item["type"] as? String {
            case "video", "gif":
                return RemoteMedia(url: url, previewURL: thumb, title: title, kind: .video, pageURL: page)
            default:
                return RemoteMedia.image(url, title: title, pageURL: page)
            }
        }
    }
}

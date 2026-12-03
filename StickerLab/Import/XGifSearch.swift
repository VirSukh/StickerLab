import Foundation
import WebKit

enum XGifError: LocalizedError {
    case needsLogin
    var errorDescription: String? { "Per cercare le GIF di X devi accedere al tuo account: X non mostra la ricerca a chi non ha fatto l'accesso." }
}

/// GIF search on X, using the user's own session.
/// X has no free search API: the search page is loaded in a web view (kept behind the list)
/// and the GIFs are read from the data the page itself receives.
/// Only one page per request: nothing runs in the background.
@MainActor
final class XGifSearch: NSObject {
    static let shared = XGifSearch()

    private(set) lazy var webView: WKWebView = makeWebView()
    private var seen = Set<String>()
    private var pending: [EmoteItem] = []
    private var lastArrival = Date.distantPast
    private var generation = 0
    /// Load of the current search; its data is accepted once the page has replaced the previous one.
    private var currentLoad: WKNavigation?
    private var accepting = false
    private var answers = 0
    private var posts = 0
    private var lastStatus = 0

    /// Why the last search found nothing.
    var report: String {
        if answers == 0 { return "X non ha mandato risultati." }
        if lastStatus != 200 { return "X ha risposto con l'errore \(lastStatus)." }
        return "X ha risposto \(answers) volte (\(posts) post), ma senza GIF."
    }
    private var rateLimited = false
    private var loadError: Error?

    private func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        // Hidden page: never play its videos.
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        controller.add(self, name: "xgifs")
        configuration.userContentController = controller
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 1200), configuration: configuration)
        view.customUserAgent = Downloader.userAgent
        view.navigationDelegate = self
        return view
    }

    // MARK: Session

    static func isLoggedIn() async -> Bool {
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        return cookies.contains { $0.name == "auth_token" && isXDomain($0.domain) && !$0.value.isEmpty }
    }

    private static func isXDomain(_ domain: String) -> Bool {
        ["x.com", "twitter.com"].contains { domain == $0 || domain.hasSuffix("." + $0) }
    }

    /// Removes X's cookies and data from the app.
    static func logOut() async {
        let dataStore = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await dataStore.dataRecords(ofTypes: types).filter { isXDomain($0.displayName) }
        await dataStore.removeData(ofTypes: types, for: records)
        for cookie in await dataStore.httpCookieStore.allCookies() where isXDomain(cookie.domain) {
            await dataStore.httpCookieStore.deleteCookie(cookie)
        }
        shared.generation += 1
        shared.webView.load(URLRequest(url: URL(string: "about:blank")!))
    }

    // MARK: Search

    /// "card_name:animated_gif" alone is not reliable (at best it covers the last week),
    /// so posts with the word "gif" and any media match too; only GIFs are kept.
    private static func searchQuery(_ text: String) -> String {
        let filter = "(gif OR card_name:animated_gif) filter:media"
        return text.isEmpty ? filter : "\(text) \(filter)"
    }

    /// Page 1 loads the search; the following pages scroll it.
    func search(_ text: String, page: Int, latest: Bool) async throws -> (emotes: [EmoteItem], hasMore: Bool) {
        generation += 1
        let id = generation
        rateLimited = false
        loadError = nil

        if page == 1 {
            seen = []
            pending = []
            lastArrival = .distantPast
            accepting = false
            answers = 0
            posts = 0
            lastStatus = 0
            var components = URLComponents(string: "https://x.com/search")!
            components.queryItems = [
                URLQueryItem(name: "q", value: Self.searchQuery(text.trimmed)),
                URLQueryItem(name: "src", value: "typed_query"),
                URLQueryItem(name: "f", value: latest ? "live" : "top"),
            ]
            currentLoad = webView.load(URLRequest(url: components.url!))
        }

        let start = Date()
        var lastScroll = page == 1 ? Date() : Date.distantPast
        while Date().timeIntervalSince(start) < 30 {
            if !pending.isEmpty {
                // Wait a moment for the rest of the batch.
                if Date().timeIntervalSince(lastArrival) > 0.8 { break }
            } else {
                if let loadError { throw loadError }
                if rateLimited { throw AppError("X ha ricevuto troppe ricerche: riprova tra un quarto d'ora.") }
                let path = webView.url?.path ?? ""
                if path.contains("/login") { throw XGifError.needsLogin }
                if Date().timeIntervalSince(lastScroll) > 2.5 {
                    lastScroll = Date()
                    webView.evaluateJavaScript("window.scrollTo(0, document.documentElement.scrollHeight)", completionHandler: nil)
                }
            }
            try await Task.sleep(nanoseconds: 250_000_000)
            guard id == generation else { throw CancellationError() }
        }

        if pending.isEmpty {
            if await !Self.isLoggedIn() { throw XGifError.needsLogin }
            guard id == generation else { throw CancellationError() }
            return ([], false)
        }
        let result = pending
        pending = []
        return (result, true)
    }

    private func receive(_ body: [String: Any]) {
        // Ignore answers that belong to a previous search.
        guard accepting else { return }
        if let status = body["status"] as? Int, status != 0 {
            answers += 1
            posts += body["posts"] as? Int ?? 0
            lastStatus = status
            if status == 429 { rateLimited = true }
        }
        for entry in body["items"] as? [[String: String]] ?? [] {
            guard let id = entry["id"], seen.insert(id).inserted,
                  let url = entry["mp4"].flatMap(URL.init(string:)), Self.isMediaHost(url),
                  let thumb = entry["thumb"].flatMap(URL.init(string:)), Self.isMediaHost(thumb) else { continue }
            let title = Self.cleanTitle(entry["text"] ?? "")
            let page = entry["page"].flatMap { $0.isEmpty ? nil : $0 } ?? "https://x.com/"
            let remote = RemoteMedia(url: url, previewURL: thumb, title: title, kind: .video, pageURL: page)
            pending.append(EmoteItem(id: "x-\(id)", name: title, animated: true, previewURL: thumb, remote: remote))
            lastArrival = Date()
        }
    }

    private static func isMediaHost(_ url: URL) -> Bool {
        url.scheme == "https" && (url.host ?? "").hasSuffix(".twimg.com")
    }

    private static func cleanTitle(_ text: String) -> String {
        let title = text
            .replacingOccurrences(of: #"https?://\S+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .htmlUnescaped
            .trimmed
        return title.isEmpty ? "GIF di X" : String(title.prefix(60))
    }

    // MARK: Page script

    /// Reads the GIFs from the search answers (and, as a backup, from the page itself).
    private static let script = """
    (function() {
      var sent = {};
      function post(items, status, posts) {
        try {
          window.webkit.messageHandlers.xgifs.postMessage({ items: items, status: status || 0, posts: posts || 0 });
        } catch (e) {}
      }
      function gifID(u) {
        var m = /tweet_video(?:_thumb)?\\/([A-Za-z0-9_-]+)/.exec(u || '');
        return m ? m[1] : null;
      }
      function add(out, id, mp4, thumb, text, page) {
        if (!id || sent[id]) return;
        sent[id] = 1;
        out.push({
          id: id,
          mp4: mp4 || 'https://video.twimg.com/tweet_video/' + id + '.mp4',
          thumb: thumb || 'https://pbs.twimg.com/tweet_video_thumb/' + id + '.jpg',
          text: text || '', page: page || ''
        });
      }
      function walk(node, text, out, depth) {
        if (!node || typeof node !== 'object' || depth > 60) return;
        if (typeof node.full_text === 'string') text = node.full_text;
        if (node.type === 'animated_gif' && node.video_info) {
          var best = null;
          (node.video_info.variants || []).forEach(function(v) {
            if (v && v.url && v.url.indexOf('.mp4') > 0 && (!best || (v.bitrate || 0) > (best.bitrate || 0))) best = v;
          });
          var page = /^https:/.test(node.expanded_url || '') ? node.expanded_url.replace(/\\/(photo|video)\\/\\d+$/, '') : '';
          if (best) add(out, gifID(best.url), best.url, node.media_url_https, text, page);
          return;
        }
        for (var k in node) walk(node[k], text, out, depth + 1);
      }
      function handle(url, status, body) {
        if (!/SearchTimeline/.test(url || '')) return;
        var out = [];
        try { walk(JSON.parse(body), '', out, 0); } catch (e) {}
        post(out, status, ((body || '').match(/"full_text"/g) || []).length);
      }
      var open = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function(method, url) {
        var request = this;
        if (/SearchTimeline/.test(String(url))) {
          request.addEventListener('load', function() {
            var type = request.responseType;
            var body = type === 'json' ? JSON.stringify(request.response)
              : (type === '' || type === 'text') ? request.responseText : '';
            handle(String(url), request.status, body);
          });
        }
        return open.apply(this, arguments);
      };
      var originalFetch = window.fetch;
      if (originalFetch) {
        window.fetch = function(input) {
          var url = String((input && input.url) || input);
          var promise = originalFetch.apply(this, arguments);
          if (/SearchTimeline/.test(url)) {
            promise.then(function(r) {
              var status = r.status;
              r.clone().text().then(function(t) { handle(url, status, t); }, function() {});
            }, function() {});
          }
          return promise;
        };
      }
      setInterval(function() {
        if (location.pathname.indexOf('/search') !== 0) return;
        var out = [];
        document.querySelectorAll('img[src*="tweet_video_thumb/"], video[src*="tweet_video/"], video[poster*="tweet_video_thumb/"]').forEach(function(el) {
          var id = gifID(el.poster) || gifID(el.src);
          var thumb = el.tagName === 'IMG' ? el.src : el.poster;
          var article = el.closest('article');
          var label = article && article.querySelector('[data-testid="tweetText"]');
          var link = article && article.querySelector('a[href*="/status/"]');
          var page = link ? link.href.replace(/(\\/status\\/\\d+).*$/, '$1') : '';
          add(out, id, '', thumb, label ? label.innerText : '', page);
        });
        if (out.length) post(out);
      }, 1500);
    })();
    """
}

extension XGifSearch: WKScriptMessageHandler {
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let host = message.frameInfo.request.url?.host, Self.isXDomain(host),
              let body = message.body as? [String: Any] else { return }
        receive(body)
    }
}

extension XGifSearch: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if navigation === currentLoad { accepting = true }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // A load replaced by a newer one is not a real error.
        if navigation === currentLoad, (error as NSError).code != NSURLErrorCancelled { loadError = error }
    }
}

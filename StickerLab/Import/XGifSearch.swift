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

    private var timelineMode = false

    /// Why the last search found nothing.
    var report: String {
        if answers == 0 { return "X non ha mandato risultati." }
        if lastStatus != 200 { return "X ha risposto con l'errore \(lastStatus)." }
        return "X ha risposto \(answers) volte (\(posts) post), ma senza GIF o video."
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
    /// so posts with the word "gif", native videos and any media match too; only GIFs and videos are kept.
    private static func searchQuery(_ text: String) -> String {
        let filter = "(gif OR card_name:animated_gif OR filter:native_video) filter:media"
        return text.isEmpty ? filter : "\(text) \(filter)"
    }

    /// Page 1 loads the search; the following pages scroll it.
    func search(_ text: String, page: Int, latest: Bool) async throws -> (emotes: [EmoteItem], hasMore: Bool) {
        generation += 1
        let id = generation
        rateLimited = false
        loadError = nil

        if page == 1 {
            resetResults(timeline: false)
            var components = URLComponents(string: "https://x.com/search")!
            components.queryItems = [
                URLQueryItem(name: "q", value: Self.searchQuery(text.trimmed)),
                URLQueryItem(name: "src", value: "typed_query"),
                URLQueryItem(name: "f", value: latest ? "live" : "top"),
            ]
            currentLoad = webView.load(URLRequest(url: components.url!))
        }
        return try await collect(page: page, generation: id)
    }

    /// GIFs and videos of a tab pinned on the user's X home (a list, a community or a custom timeline).
    /// Page 1 opens the home and taps the tab; the following pages scroll it.
    func timeline(tab: String, page: Int) async throws -> (emotes: [EmoteItem], hasMore: Bool) {
        generation += 1
        let id = generation
        rateLimited = false
        loadError = nil
        if page == 1 {
            resetResults(timeline: true)
            currentLoad = webView.load(URLRequest(url: URL(string: "https://x.com/home")!))
            try await selectTab(tab, generation: id)
        }
        return try await collect(page: page, generation: id)
    }

    private func resetResults(timeline: Bool) {
        seen = []
        pending = []
        lastArrival = .distantPast
        accepting = false
        answers = 0
        posts = 0
        lastStatus = 0
        timelineMode = timeline
    }

    /// Waits for the home tabs and taps the one named `tab`.
    private func selectTab(_ tab: String, generation id: Int) async throws {
        let argument = (try? JSONSerialization.data(withJSONObject: [tab]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        let start = Date()
        var tabsSeenAt: Date?
        var found: [String] = []
        while Date().timeIntervalSince(start) < 25 {
            try await Task.sleep(nanoseconds: 700_000_000)
            guard id == generation else { throw CancellationError() }
            if let loadError { throw loadError }
            if (webView.url?.path ?? "").contains("/login") { throw XGifError.needsLogin }
            let answer = (try? await webView.evaluateJavaScript("window.__slSelectTab ? window.__slSelectTab(\(argument)[0]) : ''")) as? String ?? ""
            guard id == generation else { throw CancellationError() }
            if answer == "clicked" || answer == "selected" { return }
            if answer.hasPrefix("missing:") {
                found = answer.dropFirst("missing:".count).split(separator: "|").map(String.init)
                if tabsSeenAt == nil { tabsSeenAt = Date() }
                // The pinned tabs can appear a moment after "For you" and "Following".
                if let seenAt = tabsSeenAt, Date().timeIntervalSince(seenAt) > 5 { break }
            }
        }
        if found.isEmpty {
            if await !Self.isLoggedIn() { throw XGifError.needsLogin }
            throw AppError("La Home di X non si è caricata. Riprova.")
        }
        throw AppError("Non trovo la scheda \"\(tab)\" nella tua Home di X.\nSchede trovate: \(found.joined(separator: ", ")).\nPuoi cambiare il nome in Impostazioni → X.")
    }

    private func collect(page: Int, generation id: Int) async throws -> (emotes: [EmoteItem], hasMore: Bool) {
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
            let isVideo = entry["kind"] == "video"
            let title = Self.cleanTitle(entry["text"] ?? "", fallback: isVideo ? "Video di X" : "GIF di X")
            let page = entry["page"].flatMap { $0.isEmpty ? nil : $0 } ?? "https://x.com/"
            let remote = RemoteMedia(url: url, previewURL: thumb, title: title, kind: .video, pageURL: page)
            let duration = isVideo ? (entry["ms"].flatMap(Double.init) ?? 0) / 1000 : nil
            pending.append(EmoteItem(id: "x-\(id)", name: title, animated: true, previewURL: thumb, remote: remote, videoDuration: duration))
            lastArrival = Date()
        }
    }

    private static func isMediaHost(_ url: URL) -> Bool {
        url.scheme == "https" && (url.host ?? "").hasSuffix(".twimg.com")
    }

    nonisolated static func cleanTitle(_ text: String, fallback: String) -> String {
        let title = text
            .replacingOccurrences(of: #"https?://\S+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .htmlUnescaped
            .trimmed
        return title.isEmpty ? fallback : String(title.prefix(60))
    }

    // MARK: Page script

    /// Reads the GIFs from the search answers (and, as a backup, from the page itself).
    /// On the home it reads GIFs and videos of the pinned tab instead.
    private static let script = """
    (function() {
      var sent = {};
      var tabReady = false, tabTime = 0;
      function isSearch() { return location.pathname.indexOf('/search') === 0; }
      // Search answers, or (on the home, once the pinned tab is open) anything but "For you" and "Following":
      // lists, communities and custom feeds use different endpoints, so none is named here.
      function wanted(url) {
        url = String(url || '');
        if (isSearch()) return /SearchTimeline/.test(url);
        return tabReady && /\\/graphql\\//.test(url) && !/\\/(HomeTimeline|HomeLatestTimeline)\\b/.test(url);
      }
      function tabName(el) { return (el.innerText || el.textContent || '').trim(); }
      window.__slSelectTab = function(name) {
        var tabs = Array.prototype.slice.call(document.querySelectorAll('[role="tab"]'));
        if (!tabs.length) return '';
        var target = name.trim().toLowerCase();
        var tab = tabs.filter(function(t) { return tabName(t).toLowerCase() === target; })[0];
        if (!tab) return 'missing:' + tabs.map(tabName).filter(Boolean).join('|');
        if (tab.getAttribute('aria-selected') === 'true') { tabReady = true; return 'selected'; }
        tabReady = true;
        tabTime = Date.now();
        tab.click();
        return 'clicked';
      };
      function post(items, status, posts) {
        try {
          window.webkit.messageHandlers.xgifs.postMessage({ items: items, status: status || 0, posts: posts || 0 });
        } catch (e) {}
      }
      function gifID(u) {
        var m = /tweet_video(?:_thumb)?\\/([A-Za-z0-9_-]+)/.exec(u || '');
        return m ? m[1] : null;
      }
      function add(out, id, mp4, thumb, text, page, kind, ms) {
        if (!id || sent[id]) return;
        sent[id] = 1;
        out.push({
          id: id,
          mp4: mp4 || 'https://video.twimg.com/tweet_video/' + id + '.mp4',
          thumb: thumb || 'https://pbs.twimg.com/tweet_video_thumb/' + id + '.jpg',
          text: text || '', page: page || '', kind: kind || 'gif', ms: String(ms || 0)
        });
      }
      function pageOf(node) {
        return /^https:/.test(node.expanded_url || '') ? node.expanded_url.replace(/\\/(photo|video)\\/\\d+$/, '') : '';
      }
      // Up to 720p: enough for a sticker and much quicker to download.
      function videoVariant(variants) {
        var mp4 = (variants || []).filter(function(v) { return v && v.url && v.url.indexOf('.mp4') > 0; });
        mp4.sort(function(a, b) { return (a.bitrate || 0) - (b.bitrate || 0); });
        var fit = mp4.filter(function(v) { return (v.bitrate || 0) <= 2200000; });
        return fit.length ? fit[fit.length - 1] : mp4[0];
      }
      function walk(node, text, out, depth) {
        if (!node || typeof node !== 'object' || depth > 60) return;
        if (typeof node.full_text === 'string') text = node.full_text;
        if (node.type === 'animated_gif' && node.video_info) {
          var best = null;
          (node.video_info.variants || []).forEach(function(v) {
            if (v && v.url && v.url.indexOf('.mp4') > 0 && (!best || (v.bitrate || 0) > (best.bitrate || 0))) best = v;
          });
          if (best) add(out, gifID(best.url), best.url, node.media_url_https, text, pageOf(node), 'gif', 0);
          return;
        }
        if (node.type === 'video' && node.video_info) {
          var video = videoVariant(node.video_info.variants);
          var vid = node.id_str || node.media_key;
          if (video && vid) add(out, 'v' + vid, video.url, node.media_url_https, text, pageOf(node), 'video', node.video_info.duration_millis);
          return;
        }
        for (var k in node) walk(node[k], text, out, depth + 1);
      }
      function handle(url, status, body) {
        if (!wanted(url)) return;
        var out = [];
        try { walk(JSON.parse(body), '', out, 0); } catch (e) {}
        post(out, status, ((body || '').match(/"full_text"/g) || []).length);
      }
      var open = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function(method, url) {
        var request = this;
        if (wanted(url)) {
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
          if (wanted(url)) {
            promise.then(function(r) {
              var status = r.status;
              r.clone().text().then(function(t) { handle(url, status, t); }, function() {});
            }, function() {});
          }
          return promise;
        };
      }
      setInterval(function() {
        // On the home, only once the pinned tab has replaced "For you".
        if (!isSearch() && !(tabReady && Date.now() - tabTime > 1500)) return;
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

import AppKit
import WebKit
import HoverReadCore

/// Reads the article behind a link without showing it: loads the page in a hidden WebKit view
/// (no cookies or logins: a fresh, non-persistent store), turns its DOM into the tree the
/// Accessibility API would give, and runs the same article extractor as ⌃⌥W.
@MainActor
final class LinkReader: NSObject, WKNavigationDelegate {
    struct Page {
        var title: String
        var text: String
        var url: String
        var words: Int
    }

    enum Failure: LocalizedError {
        case badURL, loadFailed(String), noArticle
        var errorDescription: String? {
            switch self {
            case .badURL: return "That doesn't look like a web address."
            case .loadFailed(let why): return "The page didn't load: \(why)"
            case .noArticle: return "No article found on that page."
            }
        }
    }

    private var webView: WKWebView?
    private var loaded: CheckedContinuation<Void, Error>?

    /// "example.com/post" → https://example.com/post. Only http(s).
    static func normalize(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.contains("://") { s = "https://" + s }
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host?.contains(".") == true else { return nil }
        return url
    }

    func read(_ url: URL) async throws -> Page {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = .all
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 2000), configuration: config)
        view.navigationDelegate = self
        webView = view
        defer { webView = nil }

        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            loaded = c
            view.load(URLRequest(url: url, timeoutInterval: 30))
        }
        // Many pages render their article with JavaScript after the load event.
        try await Task.sleep(for: .seconds(1.5))
        let json = try await view.evaluateJavaScript(DOMTree.script) as? String ?? ""
        guard let (page, title) = DOMTree.parse(Data(json.utf8)),
              let article = ArticleExtractor.extract(page), article.words >= 25 else { throw Failure.noArticle }
        let cleanTitle = QuestionGenerator.cleanTitle(article.title ?? title)
        return Page(title: cleanTitle.isEmpty ? (url.host() ?? "Article") : cleanTitle, text: article.text,
                    url: view.url?.absoluteString ?? url.absoluteString, words: article.words)
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated { finish(nil) }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { finish(error) }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { finish(error) }
    }

    private func finish(_ error: Error?) {
        guard let c = loaded else { return }
        loaded = nil
        if let error { c.resume(throwing: Failure.loadFailed(error.localizedDescription)) } else { c.resume() }
    }
}

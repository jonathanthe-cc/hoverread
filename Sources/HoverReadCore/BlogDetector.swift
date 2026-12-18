import Foundation

/// Tells a blog post (or a similar long-form article) apart from other web pages, so that opening
/// one can start a smart skim on its own. Uses the address, the title and the article text that
/// `ArticleExtractor` kept. Pages that are clearly something else (search, mail, feeds, video,
/// shops, docs, home and listing pages) never count, however long they are.
public enum BlogDetector {
    public struct Verdict: Equatable, Sendable {
        public var isBlog: Bool
        public var score: Int
        /// Why, for the menu and for debugging: "blog host", "dated path", …
        public var reasons: [String]
        /// The address looks like a post but the text is too short yet: the page may still be loading.
        public var worthRetry: Bool
    }

    /// Below this the page is quick to read anyway.
    public static let minimumWords = 500
    static let threshold = 3

    /// Hosts that host blogs (a post there needs less evidence).
    static let blogHosts = [
        "medium.com", "substack.com", "dev.to", "hashnode.dev", "hashnode.com", "ghost.io", "wordpress.com",
        "blogspot.com", "tumblr.com", "github.io", "bearblog.dev", "mataroa.blog", "write.as", "beehiiv.com",
        "buttondown.com", "lesswrong.com", "posthaven.com", "svbtle.com", "micro.blog", "typepad.com",
        "hackernoon.com", "towardsdatascience.com", "freecodecamp.org", "smashingmagazine.com", "css-tricks.com",
    ]

    /// Never skimmed automatically: not articles, or places where sending the text away is unwelcome.
    static let excludedHosts = [
        "google.com", "bing.com", "duckduckgo.com", "kagi.com", "search.brave.com", "perplexity.ai",
        "youtube.com", "youtu.be", "twitch.tv", "netflix.com", "x.com", "twitter.com", "facebook.com",
        "instagram.com", "threads.net", "bsky.app", "tiktok.com", "reddit.com", "news.ycombinator.com",
        "github.com", "gitlab.com", "stackoverflow.com", "stackexchange.com", "wikipedia.org",
        "amazon.com", "ebay.com", "notion.so", "figma.com", "slack.com", "discord.com", "linear.app",
        "chatgpt.com", "claude.ai", "gemini.google.com", "aistudio.google.com", "outlook.com", "icloud.com",
        "docs.python.org", "go.dev", "pkg.go.dev", "developer.mozilla.org", "developer.apple.com", "learn.microsoft.com",
        "localhost", "127.0.0.1",
    ]

    static let excludedPathParts: Set<String> = [
        "search", "tag", "tags", "category", "categories", "archive", "archives", "author", "login", "signin",
        "signup", "account", "settings", "cart", "checkout", "inbox", "feed", "page", "docs", "api", "reference",
        "terms", "privacy", "legal", "tos", "policy", "policies", "cookies", "careers", "jobs", "pricing",
    ]

    static let blogPathParts: Set<String> = [
        "blog", "blogs", "post", "posts", "p", "article", "articles", "news", "essay", "essays", "writing",
        "writings", "journal", "stories", "story", "insights", "engineering",
    ]

    public static func check(url: String?, title: String?, text: String) -> Verdict {
        guard let url, let u = URL(string: url), let scheme = u.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = u.host?.lowercased() else {
            return Verdict(isBlog: false, score: 0, reasons: ["not a web page"], worthRetry: false)
        }
        func matches(_ list: [String]) -> Bool { list.contains { host == $0 || host.hasSuffix("." + $0) } }
        let parts = u.pathComponents.filter { $0 != "/" }.map { $0.lowercased() }
        // go.dev/blog/… is a blog on a docs site.
        if matches(excludedHosts), parts.first.map({ ["blog", "blogs"].contains($0) }) != true {
            return Verdict(isBlog: false, score: 0, reasons: ["excluded site"], worthRetry: false)
        }
        if parts.isEmpty { return Verdict(isBlog: false, score: 0, reasons: ["home page"], worthRetry: false) }
        if let bad = parts.first(where: excludedPathParts.contains) {
            return Verdict(isBlog: false, score: 0, reasons: ["listing or app page (/\(bad))"], worthRetry: false)
        }

        var score = 0
        var reasons: [String] = []
        func add(_ n: Int, _ why: String) { score += n; reasons.append(why) }

        if matches(blogHosts) { add(3, "blog host") }
        if host.hasPrefix("blog.") || host.hasPrefix("engineering.") || host.hasPrefix("news.") { add(2, "blog subdomain") }
        if parts.dropLast().contains(where: blogPathParts.contains) { add(2, "blog path") }
        if isDatedPath(parts) { add(2, "dated path") }
        if let last = parts.last, isSlug(last) { add(1, "post slug") }

        let words = text.split(whereSeparator: \.isWhitespace).count
        let addressLooksRight = score >= threshold
        if words < minimumWords {
            reasons.append("\(words) words")
            return Verdict(isBlog: false, score: score, reasons: reasons, worthRetry: addressLooksRight)
        }
        if words >= 1000 { add(1, "long read") }
        let prose = proseShare(text)
        if prose >= 0.6 { add(1, "mostly prose") }
        // An essay: page after page of paragraphs, as on personal sites with plain addresses.
        if prose >= 0.85, words >= 1500 { add(1, "essay") }
        let lower = text.prefix(1500).lowercased()
        if ["min read", "minute read", "posted on", "published on", "written by", "posted by"].contains(where: lower.contains) {
            add(1, "byline")
        }
        return Verdict(isBlog: score >= threshold, score: score, reasons: reasons, worthRetry: false)
    }

    /// The page's address without its `#fragment`: jumping to a heading isn't a new page.
    public static func pageAddress(_ url: String) -> String {
        guard var c = URLComponents(string: url) else { return url }
        c.fragment = nil
        return c.string ?? url
    }

    /// `/2024/05/…` or `/2024-05-12-…`.
    public static func isDatedPath(_ parts: [String]) -> Bool {
        for (i, p) in parts.enumerated() where p.count == 4 && Int(p).map({ (1995...2100).contains($0) }) == true {
            guard i + 1 < parts.count else { continue }
            let next = parts[i + 1]
            if let m = Int(next), (1...12).contains(m) { return true }
            if months.contains(String(next.prefix(3))), next.count <= 9 { return true }
        }
        return parts.contains { $0.range(of: #"^(19|20)\d\d-\d\d-\d\d"#, options: .regularExpression) != nil }
    }

    static let months: Set<String> = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    /// `why-we-moved-off-kubernetes` or `why_we_moved.html`: three or more words joined.
    static func isSlug(_ part: String) -> Bool {
        var name = part
        for ext in [".html", ".htm", ".php", ".md"] where name.hasSuffix(ext) { name.removeLast(ext.count) }
        let words = name.split(whereSeparator: { $0 == "-" || $0 == "_" }).filter { $0.contains(where: \.isLetter) }
        return words.count >= 3
    }

    /// Share of the text's characters in plain paragraphs (not headings, lists, tables or code).
    static func proseShare(_ text: String) -> Double {
        var prose = 0, all = 0, inCode = false
        for line in text.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") { inCode.toggle(); continue }
            all += t.count
            if inCode || t.hasPrefix("#") || t.hasPrefix("- ") || t.hasPrefix("|") || t.hasPrefix("* ") { continue }
            if t.split(separator: " ").count >= 8 { prose += t.count }
        }
        return all == 0 ? 0 : Double(prose) / Double(all)
    }
}

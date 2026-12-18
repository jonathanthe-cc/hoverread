import AppKit
import ApplicationServices
import HoverReadCore

/// Watches the front browser window and, when a new page has settled, reads its article and asks
/// `BlogDetector` whether it's a blog post. If so, `onBlogPost` gets the article to skim.
///
/// Cheap while idle: every 1.5 s it reads only the front window's title (on a background queue, so
/// a busy browser can't stall the app). A page is read once its title has stayed the same for
/// two checks in a row, so flicking through tabs does nothing. Each address is skimmed once.
@MainActor
final class AutoSkimWatcher {
    static let browsers: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome", "com.google.Chrome.canary",
        "org.chromium.Chromium", "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.Browser",
        "company.thebrowser.dia", "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "com.kagi.kagimacOS",
        "ai.perplexity.comet", "org.mozilla.firefox",
    ]

    /// The page's article, when it's a blog post that hasn't been skimmed yet.
    var onBlogPost: ((CapturedSelection, BlogDetector.Verdict) -> Void)?
    /// False while something else is going on (speaking, a skim running): the check waits.
    var canStart: () -> Bool = { true }
    /// Reads the front window's article (off the main thread), as ⌃⌥W does.
    var readFrontArticle: (@escaping (CapturedSelection?) -> Void) -> Void = { $0(nil) }
    /// Hosts never skimmed automatically (menu → Smart skim → Don't auto-skim this site).
    var isBlocked: (String) -> Bool = { _ in false }

    private var timer: Timer?
    private var lastKey = ""
    private var stableChecks = 0
    private var checkedKey = ""
    private var retries = 0
    private var busy = false
    /// Addresses already skimmed (or found not to be posts), newest last.
    private var seen: [String] = []
    private let queue = DispatchQueue(label: "HoverRead.AutoSkimWatcher")

    var isRunning: Bool { timer != nil }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        lastKey = ""; checkedKey = ""; stableChecks = 0
    }

    private func tick() {
        guard !busy, AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              let id = app.bundleIdentifier, Self.browsers.contains(id) else { return }
        let pid = app.processIdentifier
        queue.async { [weak self] in
            let title = Self.focusedWindowTitle(pid: pid)
            DispatchQueue.main.async { self?.titleRead(title, pid: pid) }
        }
    }

    private func titleRead(_ title: String?, pid: pid_t) {
        guard let title, !title.isEmpty else { return }
        let key = "\(pid)|\(title)"
        if key != lastKey {
            lastKey = key; stableChecks = 0; retries = 0
            return
        }
        stableChecks += 1
        guard stableChecks >= 1, key != checkedKey else { return }
        checkedKey = key
        // Busy with something else (listening, a skim): leave this page alone rather than interrupt later.
        guard canStart() else { return }
        busy = true
        readFrontArticle { [weak self] sel in
            DispatchQueue.main.async { self?.articleRead(sel, key: key) }
        }
    }

    private func articleRead(_ sel: CapturedSelection?, key: String) {
        busy = false
        guard key == lastKey, let sel, let url = sel.url else { return }
        let page = BlogDetector.pageAddress(url)
        guard !seen.contains(page) else { return }
        if let host = URL(string: page)?.host?.lowercased(), isBlocked(host) { return }
        let verdict = BlogDetector.check(url: page, title: sel.pageTitle, text: sel.text)
        if verdict.isBlog {
            remember(page)
            onBlogPost?(sel, verdict)
        } else if verdict.worthRetry, retries < 2 {
            // The address says "post" but the text is short: the page may still be loading. Look again soon.
            retries += 1
            checkedKey = ""
            stableChecks = -2
        } else {
            remember(page)
        }
    }

    private func remember(_ page: String) {
        seen.append(page)
        if seen.count > 300 { seen.removeFirst(seen.count - 300) }
    }

    nonisolated private static func focusedWindowTitle(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let window, CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        var title: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success else { return nil }
        return title as? String
    }
}

import AppKit
import SwiftUI
import WebKit
import HoverReadCore

/// Talks to the CodeMirror page (`Resources/editor`): set the text, mark lines, follow edits and ⌘↩.
@MainActor
final class EditorBridge: NSObject, WKScriptMessageHandler {
    fileprivate var web: WKWebView?
    private var ready = false
    private var pending: [String] = []
    var onChange: (String) -> Void = { _ in }
    var onRun: () -> Void = {}

    /// The editor page: in the app's Resources, or the repository's when run with `swift run`.
    static var folder: URL? {
        let fm = FileManager.default
        if let r = Bundle.main.resourceURL?.appendingPathComponent("editor"), fm.fileExists(atPath: r.appendingPathComponent("editor.html").path) { return r }
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 {
            dir = dir.deletingLastPathComponent()
            let r = dir.appendingPathComponent("Resources/editor")
            if fm.fileExists(atPath: r.appendingPathComponent("editor.html").path) { return r }
        }
        return nil
    }

    func setText(_ text: String, language: PracticeLanguage) {
        call("HR.setDoc(\(Self.js(text)), \(Self.js(language.rawValue)))")
    }
    func mark(lines: [Int]) { call("HR.markLines(\(Self.js(lines)))") }
    func goTo(line: Int) { call("HR.goToLine(\(line))") }
    func setEditable(_ on: Bool) { call("HR.setEditable(\(on))") }
    func focus() {
        web?.window?.makeFirstResponder(web)
        call("HR.focus()")
    }

    private func call(_ js: String) {
        guard ready, let web else { pending.append(js); return }
        web.evaluateJavaScript(js)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        let body = message.body as? [String: Any] ?? [:]
        switch body["type"] as? String {
        case "ready":
            ready = true
            let queued = pending
            pending = []
            for js in queued { web?.evaluateJavaScript(js) }
        case "change": onChange(body["doc"] as? String ?? "")
        case "run": onRun()
        default: break
        }
    }

    private static func js(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]), let s = String(data: data, encoding: .utf8) else { return "null" }
        return String(s.dropFirst().dropLast())
    }
}

struct CodeEditor: NSViewRepresentable {
    let bridge: EditorBridge

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let weak = WeakHandler(bridge)
        config.userContentController.add(weak, name: "editor")
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.setValue(false, forKey: "drawsBackground")
        bridge.web = web
        if let folder = EditorBridge.folder {
            web.loadFileURL(folder.appendingPathComponent("editor.html"), allowingReadAccessTo: folder)
        } else {
            web.loadHTMLString("<p style='font: 13px -apple-system; color: gray; padding: 12px'>The code editor's files are missing. Rebuild HoverRead with scripts/build-app.sh.</p>", baseURL: nil)
        }
        return web
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    static func dismantleNSView(_ nsView: WKWebView, coordinator: ()) {
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: "editor")
    }

    /// The content controller keeps its handler alive; this keeps the bridge from being kept with it.
    @MainActor
    private final class WeakHandler: NSObject, WKScriptMessageHandler {
        weak var target: EditorBridge?
        init(_ target: EditorBridge) { self.target = target }
        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            target?.userContentController(c, didReceive: message)
        }
    }
}

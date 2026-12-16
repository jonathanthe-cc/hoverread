import Foundation

/// Per-app counters. Stores no selected text, only numbers.
struct AppStats {
    var selections = 0      // mouse-up or hotkey reads
    var axFound = 0         // selection text found through AX
    var webMarker = 0       // ...of which through web text markers
    var withBounds = 0      // highlight position available
    var clipboardTries = 0
    var clipboardFound = 0
    var hoverHits = 0       // hover detected inside a highlight
    var totalMs = 0.0
}

final class Stats {
    private(set) var byApp: [String: AppStats] = [:]

    func record(_ r: ProbeResult) {
        guard !r.secure else { return }
        var s = byApp[r.appName, default: AppStats()]
        switch r.trigger {
        case .hover:
            s.hoverHits += 1
        case .mouseUp, .hotkey:
            s.selections += 1
            s.totalMs += r.elapsedMs
            switch r.method {
            case .axText, .axFocused: s.axFound += 1
            case .axTextMarker: s.axFound += 1; s.webMarker += 1
            case .clipboard: s.clipboardFound += 1
            case .none: break
            }
            if r.found && r.method != .clipboard && r.bounds != nil { s.withBounds += 1 }
        }
        byApp[r.appName] = s
    }

    func recordClipboardTry(app: String) {
        byApp[app, default: AppStats()].clipboardTries += 1
    }

    func reset() { byApp = [:] }

    func summaryLines() -> [String] {
        byApp.sorted { $0.key < $1.key }.map { app, s in
            "\(app): AX \(s.axFound)/\(s.selections), position \(s.withBounds), hover \(s.hoverHits), ⌘C \(s.clipboardFound)/\(s.clipboardTries)"
        }
    }

    func markdown() -> String {
        var out = """
        # SelectionProbe report

        | App | Reads | AX text found | …via web markers | Position available | Hover hits | ⌘C fallback worked | Avg AX time |
        |---|---|---|---|---|---|---|---|

        """
        for (app, s) in byApp.sorted(by: { $0.key < $1.key }) {
            let avg = s.selections > 0 ? String(format: "%.1f ms", s.totalMs / Double(s.selections)) : "–"
            out += "| \(app) | \(s.selections) | \(s.axFound) | \(s.webMarker) | \(s.withBounds) | \(s.hoverHits) | \(s.clipboardFound)/\(s.clipboardTries) | \(avg) |\n"
        }
        return out
    }
}

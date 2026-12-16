import CoreGraphics

enum Trigger: String {
    case hover = "hover"
    case mouseUp = "mouse-up"
    case hotkey = "hotkey"
}

enum Method: String {
    case axText = "AX selected text"
    case axTextMarker = "AX text marker (web)"
    case axFocused = "AX focused element"
    case clipboard = "Clipboard ⌘C"
    case none = "Nothing found"
}

struct ProbeResult {
    var trigger: Trigger = .hover
    var method: Method = .none
    var text: String?
    /// Selection rectangle in screen coordinates with a top-left origin (AX convention).
    var bounds: CGRect?
    var pointerInside: Bool?
    var appName = "?"
    var bundleID = "?"
    var pid: pid_t = 0
    var role = "?"
    var secure = false
    var elapsedMs: Double = 0
    var note: String?
    /// Set when table cell breaks were restored, e.g. "3 rows, 9 cells".
    var tableNote: String?
    /// Retry number for mouse-up reads (0 = first try).
    var attempt = 0
    /// Element roles and AX error codes seen during the read. Never contains selected text.
    var diagnostics: [String] = []

    var found: Bool { !(text ?? "").isEmpty }
}

extension Array {
    var nilIfEmpty: Self? { isEmpty ? nil : self }
}

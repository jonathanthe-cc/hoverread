import AppKit
import ApplicationServices

/// Developer aid: `open -n HoverRead.app --args --dump-ax <pid> <output file>`
/// Writes an app's Accessibility tree (roles, frames, text lengths, attribute names; no text
/// content beyond 40-character labels) so reader support for new apps can be built from facts.
enum AXDump {
    static func run(pid: pid_t, to path: String) {
        var out = "AXIsProcessTrusted: \(AXIsProcessTrusted())\n"
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        var seenRoles = Set<String>()
        func attr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
            var v: CFTypeRef?
            return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
        }
        func label(_ v: CFTypeRef?) -> String {
            guard let s = v as? String, !s.isEmpty else { return "" }
            return "\"" + String(s.prefix(40)).replacingOccurrences(of: "\n", with: " ") + "\""
        }
        func frame(_ el: AXUIElement) -> String {
            guard let v = attr(el, "AXFrame"), CFGetTypeID(v) == AXValueGetTypeID() else { return "" }
            var r = CGRect.zero
            AXValueGetValue(v as! AXValue, .cgRect, &r)
            return String(format: "[%.0f,%.0f %.0fx%.0f]", r.minX, r.minY, r.width, r.height)
        }
        var count = 0
        func walk(_ el: AXUIElement, _ depth: Int) {
            guard depth < 16, count < 1500 else { return }
            count += 1
            let role = attr(el, kAXRoleAttribute) as? String ?? "?"
            let sub = attr(el, kAXSubroleAttribute) as? String ?? ""
            let desc = attr(el, kAXRoleDescriptionAttribute) as? String ?? ""
            let valueLen = (attr(el, kAXValueAttribute) as? String)?.count
            let numChars = attr(el, kAXNumberOfCharactersAttribute) as? Int
            out += String(repeating: "  ", count: depth)
                + "\(role)\(sub.isEmpty ? "" : "/\(sub)") (\(desc)) \(label(attr(el, kAXTitleAttribute))) \(label(attr(el, kAXDescriptionAttribute))) "
                + "\(frame(el))\(valueLen.map { " value:\($0)ch" } ?? "")\(numChars.map { " chars:\($0)" } ?? "")\n"
            let key = role + "/" + sub
            if !seenRoles.contains(key) {
                seenRoles.insert(key)
                var names: CFArray?
                AXUIElementCopyAttributeNames(el, &names)
                var params: CFArray?
                AXUIElementCopyParameterizedAttributeNames(el, &params)
                out += String(repeating: "  ", count: depth) + "  attrs: \((names as? [String] ?? []).joined(separator: ","))\n"
                out += String(repeating: "  ", count: depth) + "  params: \((params as? [String] ?? []).joined(separator: ","))\n"
            }
            if let kids = attr(el, kAXChildrenAttribute) as? [AXUIElement] {
                for k in kids { walk(k, depth + 1) }
            }
        }
        if let win = attr(app, kAXFocusedWindowAttribute), CFGetTypeID(win) == AXUIElementGetTypeID() {
            walk(win as! AXUIElement, 0)
        } else {
            out += "no focused window\n"
        }
        try? out.write(toFile: path, atomically: true, encoding: .utf8)
    }

    /// `--dump-web <pid> <file>`: the first web area's tree with the attributes the article
    /// reader uses (subrole, DOM id and classes, heading level, 50-character text samples).
    static func web(pid: pid_t, to path: String) {
        var out = ""
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 2.0)
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if CommandLine.arguments.contains("--enhanced") {
            AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
        Thread.sleep(forTimeInterval: 1.5)
        func attr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
            var v: CFTypeRef?
            return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
        }
        func kids(_ el: AXUIElement) -> [AXUIElement] { attr(el, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
        var queue: [AXUIElement] = (attr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        var web: AXUIElement?
        var seen = 0
        while !queue.isEmpty, seen < 3000 {
            let el = queue.removeFirst(); seen += 1
            if attr(el, kAXRoleAttribute) as? String == "AXWebArea" { web = el; break }
            queue += kids(el)
        }
        guard let web else { try? "no web area\n".write(toFile: path, atomically: true, encoding: .utf8); return }
        var names: CFArray?
        AXUIElementCopyAttributeNames(web, &names)
        out += "webarea attrs: \((names as? [String] ?? []).joined(separator: ","))\n"
        var count = 0
        func walk(_ el: AXUIElement, _ depth: Int) {
            guard depth < 60, count < 4000 else { return }
            count += 1
            let role = attr(el, kAXRoleAttribute) as? String ?? "?"
            let sub = attr(el, kAXSubroleAttribute) as? String ?? ""
            let id = attr(el, "AXDOMIdentifier") as? String ?? ""
            let cls = (attr(el, "AXDOMClassList") as? [String] ?? []).joined(separator: ".")
            var value = ""
            if let v = attr(el, kAXValueAttribute) {
                if let s = v as? String { value = "\"" + String(s.prefix(50)).replacingOccurrences(of: "\n", with: "⏎") + "\"" + (s.count > 50 ? "(\(s.count))" : "") }
                else if let n = v as? NSNumber { value = "=\(n)" }
            }
            let title = (attr(el, kAXTitleAttribute) as? String).map { "t:\"\($0.prefix(30))\"" } ?? ""
            let desc = (attr(el, kAXDescriptionAttribute) as? String).map { $0.isEmpty ? "" : "d:\"\($0.prefix(30))\"" } ?? ""
            let rd = attr(el, kAXRoleDescriptionAttribute) as? String ?? ""
            out += String(repeating: " ", count: depth) + "\(role)\(sub.isEmpty ? "" : "/" + sub) <\(rd)>"
                + (id.isEmpty ? "" : " #\(id)") + (cls.isEmpty ? "" : " .\(cls)") + " \(title) \(desc) \(value)\n"
            if role == "AXStaticText" { return }
            for k in kids(el) { walk(k, depth + 1) }
        }
        walk(web, 0)
        try? out.write(toFile: path, atomically: true, encoding: .utf8)
    }
}

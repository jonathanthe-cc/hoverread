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

    /// `--probe-text <pid> <file> [--enhanced]`: which ways of getting the screen bounds of part of a
    /// web text node work in this browser (plain ranges, text markers by index).
    static func probeText(pid: pid_t, to path: String) {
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
        func param(_ el: AXUIElement, _ name: String, _ p: CFTypeRef) -> (AXError, CFTypeRef?) {
            var v: CFTypeRef?
            let e = AXUIElementCopyParameterizedAttributeValue(el, name as CFString, p, &v)
            return (e, v)
        }
        func rectString(_ v: CFTypeRef?) -> String {
            guard let v, CFGetTypeID(v) == AXValueGetTypeID() else { return "no rect" }
            var r = CGRect.zero
            AXValueGetValue(v as! AXValue, .cgRect, &r)
            return String(format: "[%.0f,%.0f %.0fx%.0f]", r.minX, r.minY, r.width, r.height)
        }
        func kids(_ el: AXUIElement) -> [AXUIElement] { attr(el, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
        var queue: [AXUIElement] = (attr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        var web: AXUIElement?
        while !queue.isEmpty {
            let el = queue.removeFirst()
            if attr(el, kAXRoleAttribute) as? String == "AXWebArea" { web = el; break }
            queue += kids(el)
        }
        guard let web else { try? "no web area\n".write(toFile: path, atomically: true, encoding: .utf8); return }
        var params: CFArray?
        AXUIElementCopyParameterizedAttributeNames(web, &params)
        out += "webarea params: \((params as? [String] ?? []).joined(separator: ","))\n"
        // Long static texts in document order.
        var texts: [AXUIElement] = []
        var stack = [web]
        while let el = stack.popLast(), texts.count < 3 {
            if attr(el, kAXRoleAttribute) as? String == "AXStaticText" {
                if let v = attr(el, kAXValueAttribute) as? String, v.count > 60 { texts.append(el) }
                continue
            }
            stack += kids(el).reversed()
        }
        for t in texts {
            let value = attr(t, kAXValueAttribute) as? String ?? ""
            var tp: CFArray?
            AXUIElementCopyParameterizedAttributeNames(t, &tp)
            out += "\nstatic text (\(value.count) chars) frame \(rectString(attr(t, "AXFrame")))\n params: \((tp as? [String] ?? []).joined(separator: ","))\n"
            var range = CFRange(location: 10, length: 20)
            let rv = AXValueCreate(.cfRange, &range)!
            let (e1, b1) = param(t, kAXBoundsForRangeParameterizedAttribute, rv)
            out += " BoundsForRange(10,20) on text: \(e1.rawValue) \(rectString(b1))\n"
            let (e2, s2) = param(t, kAXStringForRangeParameterizedAttribute, rv)
            let units = Array(value.utf16)
            let expected = String(decoding: units[10..<min(30, units.count)], as: UTF16.self)
            let got = (s2 as? String) ?? "-"
            out += " StringForRange: \(e2.rawValue) \"\(got)\" expected \"\(expected)\"\n"
            let (e3, elRange) = param(web, "AXTextMarkerRangeForUIElement", t)
            out += " TextMarkerRangeForUIElement: \(e3.rawValue)\n"
            guard let elRange else { continue }
            let (_, startM) = param(web, "AXStartTextMarkerForTextMarkerRange", elRange)
            guard let startM else { out += " no start marker\n"; continue }
            let (e4, idx) = param(web, "AXIndexForTextMarker", startM)
            out += " IndexForTextMarker: \(e4.rawValue) \(idx.map { "\($0)" } ?? "-")\n"
            guard let i = (idx as? NSNumber)?.intValue else { continue }
            let (_, m1) = param(web, "AXTextMarkerForIndex", NSNumber(value: i + 10))
            let (_, m2) = param(web, "AXTextMarkerForIndex", NSNumber(value: i + 30))
            guard let m1, let m2 else { out += " TextMarkerForIndex failed\n"; continue }
            let (_, r) = param(web, "AXTextMarkerRangeForUnorderedTextMarkers", [m1, m2] as CFArray)
            guard let r else { out += " range from markers failed\n"; continue }
            let (_, str) = param(web, "AXStringForTextMarkerRange", r)
            let (_, b) = param(web, "AXBoundsForTextMarkerRange", r)
            out += " marker range text: \"\(str as? String ?? "-")\" bounds \(rectString(b))\n"
            var actions: CFArray?
            AXUIElementCopyActionNames(t, &actions)
            out += " actions: \((actions as? [String] ?? []).joined(separator: ","))\n"
        }
        try? out.write(toFile: path, atomically: true, encoding: .utf8)
    }
}

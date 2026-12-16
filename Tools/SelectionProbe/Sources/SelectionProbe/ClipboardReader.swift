import AppKit
import Carbon.HIToolbox

/// Fallback: press ⌘C in the frontmost app, read the pasteboard, then restore what was there.
final class ClipboardReader {
    func read() async -> String? {
        await waitForModifiersReleased()

        let pb = NSPasteboard.general
        let saved: [[(NSPasteboard.PasteboardType, Data)]] = (pb.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
        let before = pb.changeCount

        postCommandC()

        var text: String?
        for _ in 0..<40 { // up to ~400 ms
            try? await Task.sleep(nanoseconds: 10_000_000)
            if pb.changeCount != before {
                text = pb.string(forType: .string)
                break
            }
        }

        if pb.changeCount != before {
            pb.clearContents()
            let items: [NSPasteboardItem] = saved.map { pairs in
                let item = NSPasteboardItem()
                for (type, data) in pairs { item.setData(data, forType: type) }
                return item
            }
            if !items.isEmpty { pb.writeObjects(items) }
        }
        return text
    }

    /// The hotkey's ⌥⌘ may still be held; wait briefly so the app sees a clean ⌘C.
    private func waitForModifiersReleased() async {
        for _ in 0..<50 where NSEvent.modifierFlags.contains(.option) {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func postCommandC() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let key = CGKeyCode(kVK_ANSI_C)
        let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}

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
        for _ in 0..<100 { // up to ~1 s (web apps can be slow to fill the clipboard)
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

    /// The hotkey's ⌥⌘ may still be held. A held ⌥ turns our ⌘C into ⌥⌘C, which Chrome treats
    /// as "inspect element", so wait (up to 1.5 s) until the modifiers are released.
    private func waitForModifiersReleased() async {
        for _ in 0..<150 {
            let flags = NSEvent.modifierFlags.intersection([.option, .command, .shift, .control])
            if flags.isEmpty { return }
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

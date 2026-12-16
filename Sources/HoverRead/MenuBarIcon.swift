import AppKit

/// The app's symbol as a monochrome menu bar template: a highlighted line turning into a sound wave.
/// While speaking, the wave grows and the highlight opens up.
enum MenuBarIcon {
    static func image(speaking: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { _ in
            NSColor.black.setFill()
            NSColor.black.setStroke()

            func pill(_ r: NSRect) -> NSBezierPath {
                NSBezierPath(roundedRect: r, xRadius: min(r.width, r.height) / 2, yRadius: min(r.width, r.height) / 2)
            }

            // Text lines above and below.
            pill(NSRect(x: 2, y: 13.2, width: 10, height: 1.6)).fill()
            pill(NSRect(x: 2, y: 3.2, width: 7.5, height: 1.6)).fill()

            // The highlight.
            let highlight = NSRect(x: 1.5, y: 7, width: 9, height: 4)
            if speaking {
                let outline = pill(highlight.insetBy(dx: 0.6, dy: 0.6))
                outline.lineWidth = 1.2
                outline.stroke()
            } else {
                pill(highlight).fill()
            }

            // The sound wave.
            let heights: [CGFloat] = speaking ? [8, 13, 9, 5] : [6, 10, 7, 4]
            for (i, h) in heights.enumerated() {
                pill(NSRect(x: 12 + CGFloat(i) * 2.1, y: 9 - h / 2, width: 1.4, height: h)).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = speaking ? "HoverRead, speaking" : "HoverRead"
        return image
    }
}

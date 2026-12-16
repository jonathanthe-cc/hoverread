import AppKit
import SwiftUI

/// A floating panel near the pointer that never takes focus or clicks.
final class ResultPanel {
    private let panel: NSPanel
    private var hideWork: DispatchWorkItem?

    init() {
        panel = NSPanel(contentRect: .zero,
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    }

    var isVisible: Bool { panel.isVisible }

    func show(_ result: ProbeResult) {
        let host = NSHostingView(rootView: ResultView(result: result))
        let size = host.fittingSize
        panel.contentView = host

        // NSEvent.mouseLocation uses a bottom-left origin, like window frames.
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        var origin = CGPoint(x: mouse.x + 18, y: mouse.y - size.height - 18)
        if origin.x + size.width > visible.maxX { origin.x = mouse.x - size.width - 18 }
        if origin.y < visible.minY { origin.y = mouse.y + 18 }
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()

        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }

    func hide() {
        hideWork?.cancel()
        panel.orderOut(nil)
    }
}

private struct ResultView: View {
    let result: ProbeResult

    private var color: Color {
        guard result.found else { return .red }
        if result.method == .clipboard { return .yellow }
        return result.bounds == nil ? .orange : .green
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(result.method.rawValue).font(.system(size: 12, weight: .semibold))
                Spacer()
                Text(result.trigger.rawValue).font(.system(size: 10)).foregroundStyle(.secondary)
            }
            Text("\(result.appName) · \(result.role)")
                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)

            if let text = result.text, !text.isEmpty {
                Text(String(text.prefix(400)).replacingOccurrences(of: "\t", with: "  ·  "))
                    .font(.system(size: 12))
                    .lineLimit(7)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(result.note ?? "No selection found").font(.system(size: 12)).italic()
            }

            Divider()
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 2) {
                row("Characters", result.text.map { "\($0.count)" } ?? "–")
                row("Highlight position", result.bounds.map { "\(Int($0.width))×\(Int($0.height)) pt" } ?? "not available")
                row("Pointer inside", result.pointerInside.map { $0 ? "yes" : "no" } ?? "can't tell")
                row("Time", String(format: "%.1f ms", result.elapsedMs))
                if result.trigger == .mouseUp { row("Tries", "\(result.attempt + 1)") }
                if let table = result.tableNote { row("Table", table) }
            }
            .font(.system(size: 11, design: .monospaced))
        }
        .padding(10)
        .frame(width: 330, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value)
        }
    }
}

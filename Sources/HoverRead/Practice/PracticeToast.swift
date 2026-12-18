import AppKit
import SwiftUI

/// "Exercise ready": a card at the top right, like the review reminder. It never takes focus.
@MainActor
final class PracticeToast {
    var onStart: (UUID) -> Void = { _ in }

    private let panel: NSPanel
    private var hideTimer: Timer?

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    }

    func show(id: UUID, title: String, detail: String, canStart: Bool) {
        let view = PracticeToastView(title: title, detail: detail, canStart: canStart,
                                     onStart: { [weak self] in self?.hide(); self?.onStart(id) },
                                     onClose: { [weak self] in self?.hide() })
        let host = FirstClickHostingView(rootView: view)
        panel.contentView = host
        let size = host.fittingSize
        guard let screen = NSScreen.main?.visibleFrame else { return }
        let frame = CGRect(x: screen.maxX - size.width - 8, y: screen.maxY - size.height - 4, width: size.width, height: size.height)
        panel.setFrame(frame.offsetBy(dx: 24, dy: 0), display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.45
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            panel.animator().setFrame(frame, display: true)
            panel.animator().alphaValue = 1
        }
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
    }

    func hide() {
        hideTimer?.invalidate()
        guard panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.25
            panel.animator().alphaValue = 0
        }, completionHandler: { [panel] in
            MainActor.assumeIsolated { panel.orderOut(nil) }
        })
    }
}

private struct PracticeToastView: View {
    let title: String
    let detail: String
    let canStart: Bool
    let onStart: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: canStart ? "chevron.left.forwardslash.chevron.right" : "exclamationmark.triangle")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(canStart ? Color.accentColor : .orange)
                .frame(width: 40, height: 40)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.06)))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .semibold, design: .rounded))
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(3)
                    .frame(width: 240, alignment: .leading)
                HStack(spacing: 8) {
                    if canStart {
                        Button(action: onStart) {
                            Text("Start now").font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 14).padding(.vertical, 6)
                                .background(Capsule().fill(Color.accentColor)).foregroundStyle(.white)
                        }.buttonStyle(.plain)
                    }
                    Button(action: onClose) {
                        Text(canStart ? "Later" : "OK").font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(Capsule().fill(Color.primary.opacity(0.07)))
                    }.buttonStyle(.plain)
                }
                .padding(.top, 6)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
        .padding(20)
    }
}

import AppKit
import AVFoundation
import SwiftUI
import HoverReadCore

/// Plays the review chime (see `Chime`): two soft rising notes, synthesized on first use.
@MainActor
final class ChimePlayer {
    private var player: AVAudioPlayer?

    func play() {
        if player == nil {
            player = try? AVAudioPlayer(data: Chime.wav())
            player?.volume = 0.9
            player?.prepareToPlay()
        }
        player?.currentTime = 0
        player?.play()
    }
}

/// A rounded card that slides in at the top right when reviews are due. It never takes focus.
@MainActor
final class ReviewToast {
    var onReview: () -> Void = {}
    var onLater: (Double) -> Void = { _ in }

    private let panel: NSPanel
    private var hideTimer: Timer?

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false // the card draws its own soft shadow
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    }

    func show(count: Int, titles: [String]) {
        let view = ToastView(count: count, titles: titles,
                             onReview: { [weak self] in self?.hide(); self?.onReview() },
                             onLater: { [weak self] hours in self?.hide(); self?.onLater(hours) },
                             onClose: { [weak self] in self?.hide() })
        let host = ToastHostingView(rootView: view)
        panel.contentView = host
        let size = host.fittingSize
        guard let screen = NSScreen.main?.visibleFrame else { return }
        let final = CGRect(x: screen.maxX - size.width - 8, y: screen.maxY - size.height - 4, width: size.width, height: size.height)
        panel.setFrame(final.offsetBy(dx: 24, dy: 0), display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.45
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            panel.animator().setFrame(final, display: true)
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

private final class ToastHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct ToastView: View {
    let count: Int
    let titles: [String]
    let onReview: () -> Void
    let onLater: (Double) -> Void
    let onClose: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            DeckIcon(size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(count == 1 ? "1 lesson to review" : "\(count) lessons to review")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(width: 230, alignment: .leading)
                HStack(spacing: 8) {
                    Button(action: onReview) {
                        Text("Review now")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 14).padding(.vertical, 6)
                            .background(Capsule().fill(ReviewStyle.accentGradient))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    Menu {
                        Button("In an hour") { onLater(1) }
                        Button("In 3 hours") { onLater(3) }
                        Button("Tomorrow") { onLater(Self.hoursUntilTomorrowMorning) }
                    } label: {
                        Text("Later").font(.system(size: 12, weight: .medium))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Capsule().fill(Color.primary.opacity(0.07)))
                }
                .padding(.top, 6)
            }
        }
        .padding(16)
        .overlay(alignment: .topTrailing) {
            if hovering {
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                        .frame(width: 18, height: 18).background(Circle().fill(Color.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .padding(8)
            }
        }
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
        .padding(20) // room for the shadow
        .onHover { hovering = $0 }
    }

    private var subtitle: String {
        guard let first = titles.first else { return "" }
        return titles.count == 1 ? first : "\(first) and \(titles.count - 1) more"
    }

    static var hoursUntilTomorrowMorning: Double {
        let cal = Calendar.current
        let morning = cal.nextDate(after: Date(), matching: DateComponents(hour: 9), matchingPolicy: .nextTime) ?? Date().addingTimeInterval(86_400)
        return max(1, morning.timeIntervalSinceNow / 3600)
    }
}

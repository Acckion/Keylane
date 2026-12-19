import AppKit
import SwiftUI

enum ToastStyle {
    case neutral
    case success
    case failure

    var symbol: String? {
        switch self {
        case .neutral: nil
        case .success: "checkmark.circle.fill"
        case .failure: "exclamationmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .neutral: .secondary
        case .success: .green
        case .failure: .red
        }
    }
}

/// A short feedback message in a floating capsule.
struct ToastBubble: View {
    let message: String
    let style: ToastStyle
    let dismiss: () -> Void
    var showsDismiss = true

    var body: some View {
        HStack(spacing: 10) {
            if showsDismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 28, height: 28)
                        .background(.primary.opacity(0.10), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭提示")
            }

            if let symbol = style.symbol {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(style.color)
                    .accessibilityHidden(true)
            }

            Text(message)
                .font(.system(size: 14, weight: .medium))
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, showsDismiss ? 9 : 18)
        .padding(.trailing, 18)
        .padding(.vertical, showsDismiss ? 8 : 12)
        .frame(maxWidth: 420)
        .glassEffect(.regular, in: Capsule())
    }
}

private final class ToastPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Presents feedback independently of launcher visibility.
final class ToastPresenter {
    private var panel: ToastPanel?
    private var dismissal: DispatchWorkItem?

    func owns(_ window: NSWindow?) -> Bool {
        guard let panel else { return false }
        return window === panel
    }

    func show(_ message: String, style: ToastStyle = .neutral, duration: TimeInterval = 3) {
        present(message, style: style, duration: duration, screen: nil, isHUD: false)
    }

    func showHUD(_ message: String, style: ToastStyle = .neutral, screen: NSScreen? = nil) {
        present(message, style: style, duration: 2.5, screen: screen, isHUD: true)
    }

    static func frame(size: NSSize, visibleArea: NSRect, isHUD: Bool) -> NSRect {
        let inset = isHUD ? min(160, max(48, visibleArea.height * 0.13)) : 28
        return NSRect(x: visibleArea.midX - size.width / 2, y: visibleArea.minY + inset,
                      width: size.width, height: size.height)
    }

    private func present(_ message: String, style: ToastStyle, duration: TimeInterval, screen preferred: NSScreen?, isHUD: Bool) {
        guard let screen = preferred ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        dismissal?.cancel()

        let panel = self.panel ?? ToastPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.panel = panel
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]

        panel.ignoresMouseEvents = isHUD
        let host = NSHostingView(rootView: ToastBubble(message: message, style: style,
            dismiss: { [weak self] in self?.hide() }, showsDismiss: !isHUD))
        panel.contentView = host
        panel.setFrame(Self.frame(size: host.fittingSize, visibleArea: screen.visibleFrame, isHUD: isHUD), display: true)
        panel.orderFrontRegardless()
        NSAccessibility.post(element: host, notification: .announcementRequested,
                             userInfo: [.announcement: message])

        let dismissal = DispatchWorkItem { [weak self] in self?.hide() }
        self.dismissal = dismissal
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: dismissal)
    }

    func hide() {
        dismissal?.cancel()
        dismissal = nil
        panel?.orderOut(nil)
    }
}

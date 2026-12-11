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

/// Shared content only. Presentation lifetime and actions are owned by each host.
struct LauncherFeedbackTitle: View {
    enum Kind {
        case message(ToastStyle)
        case progress
    }

    let title: String
    let kind: Kind
    var compact = false

    var body: some View {
        HStack(spacing: compact ? 10 : 8) {
            Group {
                switch kind {
                case .progress:
                    ProgressView().controlSize(.small)
                case .message(let style):
                    if let symbol = style.symbol {
                        Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(style.color)
                    }
                }
            }.accessibilityHidden(true)
            Text(title)
                .font(compact ? .system(size: 14, weight: .medium) : .headline)
                .lineLimit(compact ? 3 : nil)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct LauncherFeedbackCard: View {
    struct Action {
        let title: String
        let perform: () -> Void
    }
    let title: String
    let kind: LauncherFeedbackTitle.Kind
    let message: String?
    var primary: Action? = nil
    var secondary: Action? = nil
    var testMarker: ((String) -> AnyView)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LauncherFeedbackTitle(title: title, kind: kind)
            if let message, !message.isEmpty { Text(message).foregroundStyle(.secondary) }
            if primary != nil || secondary != nil {
                ViewThatFits(in: .horizontal) {
                    HStack { actions }
                    VStack(alignment: .leading) { actions }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: 360, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .background(testMarker?("feedback"))
    }

    @ViewBuilder private var actions: some View {
        if let primary { Button(primary.title, action: primary.perform).background(testMarker?("primary")) }
        if let secondary { Button(secondary.title, action: secondary.perform).background(testMarker?("secondary")) }
    }
}

/// A short feedback message in a floating capsule.
struct ToastBubble: View {
    let message: String
    let style: ToastStyle
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .background(.primary.opacity(0.10), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭提示")

            LauncherFeedbackTitle(title: message, kind: .message(style), compact: true)
        }
        .padding(.leading, 9)
        .padding(.trailing, 18)
        .padding(.vertical, 8)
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
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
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

        let host = NSHostingView(rootView: ToastBubble(message: message, style: style, dismiss: { [weak self] in self?.hide() }))
        panel.contentView = host
        let size = host.fittingSize
        let area = screen.visibleFrame
        panel.setFrame(NSRect(x: area.midX - size.width / 2, y: area.minY + 28,
                              width: size.width, height: size.height), display: true)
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

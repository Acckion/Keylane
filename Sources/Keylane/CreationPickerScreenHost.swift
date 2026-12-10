import AppKit
import KeylaneCore
import SwiftUI

/// A transparent child window avoids clipping to the launcher window while
/// still following its Space, stacking order, and lifetime.
final class CreationPickerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    fileprivate var acquiringFocus = false

    static func takesFocus(from parent: NSWindow) -> Bool {
        parent.childWindows?.contains {
            guard let panel = $0 as? CreationPickerPanel else { return false }
            return panel.acquiringFocus || panel.isKeyWindow
        } == true
    }
}

struct CreationPickerScreenHost: NSViewRepresentable {
    let menu: CreationPickerMenu
    let trigger: CGRect
    let theme: ThemeDefinition?

    func makeNSView(context: Context) -> Boundary { Boundary() }
    func updateNSView(_ view: Boundary, context: Context) {
        view.configure(menu: menu, trigger: trigger, theme: theme)
    }
    static func dismantleNSView(_ view: Boundary, coordinator: ()) { view.close(restoreFocus: true) }

    final class Boundary: NSView, NSWindowDelegate {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private var panel: CreationPickerPanel?
        private var hosting: NSHostingView<AnyView>?
        private var outsideClick: Any?
        private var hiddenObserver: NSObjectProtocol?
        private var id: String?
        private var dismiss: (() -> Void)?
        private var update: (() -> Void)?
        private var positioning: (trigger: CGRect, viewport: CGRect, width: CGFloat)?
        private var retired = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { close(restoreFocus: false) }
            else { scheduleUpdate() }
        }
        override func layout() {
            super.layout()
            scheduleUpdate()
        }
        private func scheduleUpdate() {
            DispatchQueue.main.async { [weak self] in self?.update?() }
        }
        func configure(menu: CreationPickerMenu, trigger: CGRect, theme: ThemeDefinition?) {
            if let id, id != menu.id {
                close(restoreFocus: true)
                retired = false
            }
            id = menu.id
            update = { [weak self] in self?.present(menu: menu, trigger: trigger, theme: theme) }
            scheduleUpdate()
        }

        private func present(menu: CreationPickerMenu, trigger: CGRect, theme: ThemeDefinition?) {
            guard !retired, let parent = window, parent.isVisible,
                  let screen = parent.screen ?? NSScreen.main, !bounds.isEmpty else { return }
            let field = parent.convertToScreen(convert(trigger, to: nil))
            let visible = screen.visibleFrame.insetBy(dx: 8, dy: 8)
            // The shared placement policy uses top-down coordinates.
            let anchor = CGRect(x: field.minX, y: -field.maxY, width: field.width, height: field.height)
            let screenBounds = CGRect(x: visible.minX, y: -visible.maxY, width: visible.width, height: visible.height)
            let viewport = LauncherPickerMenuGeometry.screenViewport(trigger: anchor, visibleScreen: screenBounds)
            let width = min(menu.preferredWidth ?? anchor.width, viewport.width)
            guard width > 0, viewport.height >= 80 else { return }
            let rows = LauncherPickerMenuGeometry.visibleRows(in: viewport, chromeHeight: 80)
            let minHeight = min(LauncherPickerMenuGeometry.screenMinimumHeight, viewport.height)
            positioning = (anchor, viewport, width)
            dismiss = menu.dismiss
            let content = AnyView(menu.content(width, rows).id(menu.id)
                .environment(\.keylaneTheme, theme)
                .frame(width: width)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: minHeight, maxHeight: viewport.height, alignment: .top)
                .modifier(LauncherMenuSurface(open: true))
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { [weak self] height in
                    DispatchQueue.main.async { [weak self] in self?.resize(height: height) }
                })
            if let hosting {
                hosting.rootView = content
                resize(height: hosting.fittingSize.height)
                return
            }
            let child = CreationPickerPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false)
            child.isReleasedWhenClosed = false
            child.isOpaque = false
            child.backgroundColor = .clear
            child.hasShadow = false
            child.hidesOnDeactivate = false
            child.appearance = parent.appearance
            child.delegate = self
            let host = NSHostingView(rootView: content)
            host.sizingOptions = []
            child.contentView = host
            panel = child
            hosting = host
            resize(height: max(minHeight, host.fittingSize.height))
            parent.addChildWindow(child, ordered: .above)
            outsideClick = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self, weak child, weak parent] event in
                guard let self, let child, event.window !== child else { return event }
                let clickedParent = parent != nil && event.window === parent
                self.finish(restoreFocus: clickedParent)
                return clickedParent ? nil : event
            }
            hiddenObserver = NotificationCenter.default.addObserver(forName: .launcherHidden, object: nil, queue: .main) { [weak self] _ in
                self?.finish(restoreFocus: false)
            }
            child.acquiringFocus = true
            child.makeKeyAndOrderFront(nil)
            child.acquiringFocus = false
        }

        private func resize(height: CGFloat) {
            guard let panel, let positioning, height > 0 else { return }
            let frame = LauncherPickerMenuGeometry.frame(trigger: positioning.trigger,
                menu: .init(width: positioning.width, height: height), viewport: positioning.viewport)
            let screen = CGRect(x: frame.minX, y: -frame.maxY, width: frame.width, height: frame.height)
            if panel.frame != screen { panel.setFrame(screen, display: true) }
        }

        func windowDidResignKey(_ notification: Notification) {
            finish(restoreFocus: false)
        }

        private func finish(restoreFocus: Bool) {
            let action = dismiss
            close(restoreFocus: restoreFocus)
            action?()
        }

        func close(restoreFocus: Bool) {
            let parent = panel?.parent
            let wasKey = panel?.isKeyWindow == true
            if let outsideClick { NSEvent.removeMonitor(outsideClick) }
            if let hiddenObserver { NotificationCenter.default.removeObserver(hiddenObserver) }
            outsideClick = nil
            hiddenObserver = nil
            retired = true
            dismiss = nil
            update = nil
            panel?.delegate = nil
            if let panel {
                parent?.removeChildWindow(panel)
                panel.orderOut(nil)
            }
            panel = nil
            hosting = nil
            if restoreFocus, wasKey, parent?.isVisible == true { parent?.makeKey() }
        }
    }
}

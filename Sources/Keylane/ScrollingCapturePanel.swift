import AppKit

/// Nonactivating capture controls must remain reachable while the target app is active.
final class ScrollingCapturePanel: NSPanel, NSWindowDelegate {
    var onClose: (() -> Void)?

    init(rect: CGRect) {
        super.init(contentRect: rect, styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "截长图 · 屏幕正文区域"
        level = .floating
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        delegate = self
    }

    func windowWillClose(_ notification: Notification) {
        let callback = onClose
        onClose = nil
        callback?()
    }
}

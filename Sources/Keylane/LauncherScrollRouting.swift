import AppKit

/// Retain wheel ownership in this launcher window. Native row receivers and
/// transparent SwiftUI chrome must deliver to an actual scroll view, rather
/// than forwarding an unhandled wheel through the window's responder chain.
@MainActor
enum LauncherScrollRouting {
    private struct Delivery: Hashable {
        let window: ObjectIdentifier
        let event: ObjectIdentifier
    }
    private static var delivering: Set<Delivery> = []
    @discardableResult
    static func route(_ event: NSEvent, from receiver: NSView) -> Bool {
        guard event.type == .scrollWheel, let window = receiver.window, window.isVisible,
              event.window == nil || event.window === window,
              let content = window.contentView else { return false }
        let point = event.window == nil ? window.convertPoint(fromScreen: event.locationInWindow) : event.locationInWindow
        guard content.visibleRect.contains(content.convert(point, from: nil)),
              receiver.visibleRect.contains(receiver.convert(point, from: nil)) else { return false }
        let delivery = Delivery(window: ObjectIdentifier(window), event: ObjectIdentifier(event))
        guard delivering.insert(delivery).inserted else { return true }
        defer { delivering.remove(delivery) }
        if let scroll = receiver.enclosingScrollView {
            scroll.scrollWheel(with: event)
        } else if let scroll = scrollView(in: receiver, at: point) {
            scroll.scrollWheel(with: event)
        }
        // An empty/loading surface or an exhausted list still owns this event.
        // Do not forward it outside the launcher simply because nothing moved.
        return true
    }

    private static func scrollView(in view: NSView, at point: NSPoint) -> NSScrollView? {
        guard !view.isHiddenOrHasHiddenAncestor, view.alphaValue > 0,
              view.visibleRect.contains(view.convert(point, from: nil)) else { return nil }
        for child in view.subviews.reversed() {
            if let scroll = scrollView(in: child, at: point) { return scroll }
        }
        return view as? NSScrollView
    }
}

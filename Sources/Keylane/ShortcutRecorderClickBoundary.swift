import AppKit
import SwiftUI

/// Runs confirmation before AppKit's transient popover handles the same click.
struct ShortcutRecorderClickBoundary: NSViewRepresentable {
    let onOutside: () -> Bool

    func makeNSView(context: Context) -> BoundaryView { BoundaryView() }
    func updateNSView(_ view: BoundaryView, context: Context) { view.onOutside = onOutside }
    static func dismantleNSView(_ view: BoundaryView, coordinator: ()) { view.stop() }

    final class BoundaryView: NSView {
        var onOutside: (() -> Bool)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                guard let self, let host = self.window, let clicked = event.window else { return event }
                if clicked === host {
                    let point = self.convert(event.locationInWindow, from: nil)
                    if self.bounds.contains(point) { return event }
                } else {
                    var ancestor = clicked.parent
                    while let window = ancestor {
                        // Attached menus and panels are part of the editor.
                        if window === host { return event }
                        ancestor = window.parent
                    }
                }
                return self.onOutside?() == true ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

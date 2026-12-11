import AppKit
import SwiftUI

@main
struct LauncherFeedbackCheck {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        var actions = 0

        func render<Content: View>(_ content: Content) {
            let view = NSHostingView(rootView: content.frame(width: 310).padding(12))
            view.frame.size = view.fittingSize
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                preconditionFailure("Feedback component could not render")
            }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            precondition(bitmap.pixelsWide >= 310 && bitmap.pixelsHigh > 24)
        }

        render(LauncherConfirmationContent(title: "Delete this record?", message: "This is an isolated fixture.",
            cancelTitle: "Cancel", acceptTitle: "Delete", destructive: true, emphasizesAccept: true,
            cancel: { actions += 1 }, accept: { actions += 1 }) {
            Image(systemName: "exclamationmark.circle")
        } details: {
            Toggle("Remember", isOn: .constant(false))
        })
        render(LauncherConfirmationContent(title: "Allow once?", cancelTitle: "Deny", acceptTitle: "Allow",
            cancel: { actions += 1 }, accept: { actions += 1 }) {
            EmptyView()
        } details: {
            Text("Only applies to this request.")
        })
        for kind: LauncherFeedbackTitle.Kind in [.progress, .message(.success), .message(.failure), .message(.neutral)] {
            render(LauncherFeedbackCard(title: "Fixture feedback", kind: kind, message: "A short detail.",
                primary: .init(title: "Open the related extension command", perform: { actions += 1 }),
                secondary: .init(title: "Dismiss this message", perform: { actions += 1 })))
        }
        render(ToastBubble(message: "Fixed host feedback", style: .success, dismiss: { actions += 1 }))
        precondition(actions == 0, "Rendering a confirmation or feedback must not run any action")
        print("PASS shared confirmation and all feedback styles render without dispatching actions")
    }
}

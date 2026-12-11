import SwiftUI

/// Conversation typography is shared by both presentations; release notes keep their own defaults.
struct AIConversationMarkdownBody: View {
    let text: String
    var scale: Double = 1
    var allowsLinks = true

    var body: some View {
        LauncherMarkdownBody(text: text, textScale: scale, links: allowsLinks ? .web : .disabled)
            .font(.system(size: 14 * scale))
    }
}

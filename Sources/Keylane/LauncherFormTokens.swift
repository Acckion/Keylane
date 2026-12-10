import SwiftUI

/// Presentation shared by selected values; ownership and removal stay with the caller.
struct LauncherFormToken<Icon: View>: View {
    let title: String
    let remove: () -> Void
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        HStack(spacing: 5) {
            icon()
            Text(title).lineLimit(1).truncationMode(.middle).frame(maxWidth: 240)
            Button(action: remove) {
                Image(systemName: "xmark").font(.system(size: 9))
            }
            .buttonStyle(.plain)
            .help("移除 " + title)
            .accessibilityLabel("移除 " + title)
        }
        .padding(.horizontal, 7).padding(.vertical, 4)
        .background(.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// Wrapping layout for tokens and their caller-owned input.
struct LauncherFormTokenLayout: Layout {
    private func placements(_ views: Subviews, width: CGFloat) -> ([CGPoint], CGFloat) {
        var x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0
        var points: [CGPoint] = []
        for view in views {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += height + 4; height = 0 }
            points.append(CGPoint(x: x, y: y)); x += size.width + 4; height = max(height, size.height)
        }
        return (points, y + height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 340
        return CGSize(width: width, height: placements(subviews, width: width).1)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (points, _) = placements(subviews, width: bounds.width)
        for (index, view) in subviews.enumerated() {
            view.place(at: CGPoint(x: bounds.minX + points[index].x, y: bounds.minY + points[index].y), proposal: .unspecified)
        }
    }
}

/// Keeps comma-separated tags as editable text, including the caller's parsing and focus behavior.
struct LauncherFormTagTextEntry: View {
    let placeholder: String
    @Binding var text: String

    init(_ placeholder: String, text: Binding<String>) {
        self.placeholder = placeholder
        _text = text
    }

    var body: some View {
        LauncherFormTextEntry(placeholder, text: $text)
    }
}

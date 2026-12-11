import SwiftUI

/// A result surface describes its state without coupling it to selection or query lifecycle.
struct ResultContentStatus: View {
    enum Kind { case loading, empty, failure }
    struct Action {
        let title: String
        let perform: () -> Void
    }

    let kind: Kind
    let title: String
    var customIcon: AnyView? = nil
    var message: String? = nil
    var action: Action? = nil

    var body: some View {
        VStack(spacing: 14) {
            if kind == .loading {
                ProgressView().controlSize(.small).accessibilityHidden(true)
            } else if let customIcon {
                customIcon.frame(width: 64, height: 64).accessibilityHidden(true)
            } else if kind == .failure {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 36, weight: .light)).foregroundStyle(.secondary)
                    .frame(width: 64, height: 64).accessibilityHidden(true)
            } else {
                ZStack(alignment: .topLeading) {
                    Image(systemName: "macwindow")
                        .font(.system(size: 48, weight: .light))
                        .foregroundStyle(.quaternary)
                        .padding(.leading, 8)
                        .padding(.top, 6)
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .accessibilityHidden(true)
            }
            Text(title).font(VisualStyle.rowText.weight(.medium)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let message, !message.isEmpty {
                Text(message).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            if kind != .loading, let action {
                Button(action.title, action: action.perform)
                    .font(VisualStyle.rowText.weight(.medium))
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .padding(.top, 4)
            }
        }
    }
}

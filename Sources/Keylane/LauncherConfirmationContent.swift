import SwiftUI

/// Presentation only; callers retain ownership of confirmation state and authorization.
struct LauncherConfirmationContent<Icon: View, Details: View>: View {
    let title: String
    var message: String? = nil
    let cancelTitle: String
    let acceptTitle: String
    var destructive: Bool = false
    var emphasizesAccept: Bool = false
    let cancel: () -> Void
    let accept: () -> Void
    @ViewBuilder let icon: () -> Icon
    @ViewBuilder let details: () -> Details

    enum Control { case cancel, accept }

    var body: some View { layout { _ in EmptyView() } }

    func layout<Marker: View>(@ViewBuilder buttonBackground: (Control) -> Marker) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                icon().accessibilityHidden(true)
                Text(title).font(.headline)
            }
            if let message {
                Text(message).foregroundStyle(.secondary)
            }
            details()
            HStack {
                Button(cancelTitle, action: cancel).buttonStyle(.bordered)
                    .background { buttonBackground(.cancel) }
                acceptButton.background { buttonBackground(.accept) }
            }
        }
    }

    @ViewBuilder private var acceptButton: some View {
        if emphasizesAccept && destructive {
            Button(acceptTitle, role: .destructive, action: accept)
                .buttonStyle(.borderedProminent)
                .tint(.red)
        } else if emphasizesAccept {
            Button(acceptTitle, action: accept).buttonStyle(.borderedProminent)
        } else {
            Button(acceptTitle, role: destructive ? .destructive : nil, action: accept)
                .buttonStyle(.bordered)
        }
    }
}

import KeylaneCore
import SwiftUI

/// Shared by every extension page shape. The host owns event validation.
struct ExtensionPageFeedback: ViewModifier {
    typealias Toast = MacOSReviewedViewSession.Detail.Toast
    let toast: Toast?
    let isBlocked: Bool
    let send: (String) -> Void
    var testMarker: ((String) -> AnyView)? = nil

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottomTrailing) {
            if !isBlocked, let toast {
                let kind: LauncherFeedbackTitle.Kind = switch toast.style {
                case .animated: .progress
                case .success: .message(.success)
                case .failure: .message(.failure)
                case nil: .message(.neutral)
                }
                LauncherFeedbackCard(title: toast.title, kind: kind, message: toast.message,
                    primary: toast.primary.map { item in .init(title: item.title, perform: { send(item.id) }) },
                    secondary: toast.secondary.map { item in .init(title: item.title, perform: { send(item.id) }) },
                    testMarker: testMarker)
                    .padding(.trailing, VisualStyle.launcherEdgeInset)
                    .padding(.bottom, VisualStyle.launcherBottomInset)
            }
        }
    }
}

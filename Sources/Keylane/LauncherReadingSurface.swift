import SwiftUI

/// Supplies launcher chrome clearance without owning the document, selection or links.
struct LauncherReadingSurface<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        ScrollView {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.bottom, VisualStyle.launcherEdgeInset)
        }
        .launcherScrollInsets()
        .launcherScrollEdgeFade()
    }
}

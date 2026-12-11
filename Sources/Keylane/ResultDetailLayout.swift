import SwiftUI
import AppKit

/// Reusable secondary-screen layout. Each pane owns its scrolling and selection.
struct ResultDetailLayout<Results: View, Detail: View, EmptyState: View>: View {
    let hasResults: Bool
    @ViewBuilder let results: () -> Results
    @ViewBuilder let detail: () -> Detail
    @ViewBuilder let emptyState: () -> EmptyState

    var resultsFraction: CGFloat = 0.40

    var body: some View {
        if hasResults {
            splitContent
        } else {
            emptyState()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 24)
                .padding(.top, VisualStyle.launcherTopInset)
                .padding(.bottom, VisualStyle.launcherBottomInset)
        }
    }

    private var splitContent: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                results().frame(width: geometry.size.width * resultsFraction)
                Divider()
                    .mask {
                        VStack(spacing: 0) {
                            let headerOpacity = Color.black.opacity(0.4)
                            headerOpacity.frame(height: VisualStyle.launcherTopInset - 10)
                            LinearGradient(colors: [headerOpacity, .black], startPoint: .top, endPoint: .bottom)
                                .frame(height: 10)
                            Color.black
                        }
                    }
                detail().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

/// Compatibility wrapper for existing result pages with a terminal empty state.
struct ResultDetailEmptyState: View {
    typealias Action = ResultContentStatus.Action

    var title = "没有匹配结果"
    var customIcon: AnyView? = nil
    var message: String?
    var action: Action?

    var body: some View {
        ResultContentStatus(kind: .empty, title: title, customIcon: customIcon, message: message, action: action)
    }
}

/// Shared icon-and-title label used inside secondary-screen menu buttons.
struct SecondaryPageBadge: View {
    let title: String
    let symbol: String
    let artwork: NSImage?

    private static let iconSize: CGFloat = 21
    private static let leadingInset = (VisualStyle.launcherControlDiameter - iconSize) / 2 + 2
    private static let iconSpacing: CGFloat = 6
    private static let trailingInset: CGFloat = 12

    static func width(for title: String) -> CGFloat {
        let textWidth = (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]).width
        return leadingInset + iconSize + iconSpacing + textWidth + trailingInset
    }
    var body: some View {
        HStack(spacing: Self.iconSpacing) {
            Group {
                if let artwork {
                    ModuleArtworkImage(image: artwork)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white)
                        .frame(width: Self.iconSize, height: Self.iconSize)
                        .background(.blue.gradient, in: RoundedRectangle(cornerRadius: 5))
                }
            }
            .frame(width: Self.iconSize, height: Self.iconSize)
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(.primary).lineLimit(1)
        }
        .padding(.leading, Self.leadingInset)
        .padding(.trailing, Self.trailingInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: VisualStyle.launcherControlDiameter)
        .accessibilityElement(children: .combine)
    }
}

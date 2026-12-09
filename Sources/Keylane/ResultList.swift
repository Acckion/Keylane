import SwiftUI
import KeylaneCore

extension EnvironmentValues {
    @Entry var launcherScrollTopRequest = 0
}

/// Shared scrolling surface. Secondary screens supply only rows and their empty state.
struct ResultListScrollView<Content: View>: View {
    @Environment(\.launcherScrollTopRequest) private var scrollTopRequest
    @Namespace private var top
    @ViewBuilder let content: () -> Content
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 0).id(top).accessibilityHidden(true)
                    content()
                }
                .padding(.horizontal, VisualStyle.launcherEdgeInset)
                .padding(.bottom, VisualStyle.launcherEdgeInset)
            }
            .launcherScrollInsets()
            .launcherScrollEdgeFade()
            .onChange(of: scrollTopRequest) { _, _ in proxy.scrollTo(top, anchor: .top) }
        }
    }
}

/// Shared section chrome. Results keep their own identities for selection and scrolling.
struct ResultListSection<Content: View>: View {
    let title: String
    var isFirst = false
    var subtitle: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        Section {
            content()
        } header: {
            HStack(spacing: 6) {
                Text(title)
                if let subtitle { Text(subtitle).font(.caption).lineLimit(1) }
            }
                .font(VisualStyle.sectionText)
                .foregroundStyle(.secondary)
                .padding(.horizontal, ResultListRowLayout.standard.horizontalInset)
                .padding(.top, isFirst ? 3 : 12)
                .padding(.bottom, 6)
                .accessibilityAddTraits(.isHeader)
        }
    }
}

struct SelectableResultList<ID: Hashable, Content: View>: View {
    let selection: ID?
    var query: String? = nil
    var firstResult: ID? = nil
    var revealAfterLoading = false
    var revealInitialSelection = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollViewReader { proxy in
            ResultListScrollView(content: content)
                .onAppear {
                    if revealInitialSelection, let selection, selection != firstResult { proxy.scrollTo(selection) }
                }
                .onChange(of: selection) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
                .onChange(of: revealAfterLoading) { _, ready in
                    if ready, let selection { proxy.scrollTo(selection) }
                }
                .onChange(of: query) { _, _ in
                    if let firstResult { proxy.scrollTo(firstResult, anchor: .top) }
                }
        }
    }
}

extension View {
    func launcherScrollEdgeFade(top: CGFloat = VisualStyle.launcherTopInset,
                                bottom: CGFloat = VisualStyle.launcherBottomInset + 22) -> some View {
        scrollEdgeEffectHidden(for: .top)
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: top)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: bottom)
                }
            }
    }

    func launcherScrollInsets(top: Bool = true, bottom: Bool = true) -> some View {
        let topInset = top ? VisualStyle.launcherTopInset : 0
        let bottomInset = bottom ? VisualStyle.launcherBottomInset : 0
        return scrollIndicators(.visible, axes: .vertical)
            .contentMargins(.top, topInset, for: .scrollContent)
            .contentMargins(.bottom, bottomInset, for: .scrollContent)
            .contentMargins(.top, topInset, for: .scrollIndicators)
            .contentMargins(.bottom, bottomInset, for: .scrollIndicators)
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
    }
}

/// Keeps mouse activation and the scroll target on the same result identity.
struct ResultListButton<ID: Hashable, Label: View>: View {
    @Environment(\.isEnabled) private var isEnabled
    let id: ID
    var disabled = false
    var lightweightClick = false
    var fileDrag: ResultFileDrag? = nil
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action) {
            label().frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.interaction, Rectangle())
        }
            .buttonStyle(.plain)
            .allowsWindowActivationEvents(lightweightClick ? true : nil)
            .disabled(disabled)
            .overlay {
                if !disabled && isEnabled && (!lightweightClick || fileDrag != nil) {
                    // The native receiver owns the entire row, including empty
                    // space. It also accepts the first click in an inactive panel.
                    ResultFileDragSurface(source: fileDrag, click: action).accessibilityHidden(true)
                }
            }
            .id(id)
    }
}

enum ResultListRowLayout {
    case standard
    case root

    var horizontalInset: CGFloat {
        switch self {
        case .standard: return 10
        case .root: return 13
        }
    }
}

/// Owns result selection, icon size and row metrics for root and secondary lists.
struct ResultListRow<Icon: View, Content: View>: View {
    let selected: Bool
    var height: CGFloat = 40
    var layout: ResultListRowLayout = .standard
    var showsIcon = true
    @ViewBuilder let icon: () -> Icon
    @ViewBuilder let content: () -> Content
    var body: some View {
        HStack(spacing: layout.horizontalInset) {
            if showsIcon { icon().frame(width: 26, height: 26) }
            content().frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.horizontal, layout.horizontalInset).frame(height: height)
            .background {
                if selected { RoundedRectangle(cornerRadius: 9).fill(ThemeSelectionStyle(normalOpacity: 0.10, increasedOpacity: 0.22)) }
            }
            .contentShape(Rectangle())
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}


/// Content layout for result rows. Callers can supply highlighted title text
/// while the row retains ownership of selection and hit testing.
struct ResultRowText<Title: View, Accessories: View>: View {
    enum Placement { case inline, below }
    let subtitle: String?
    var placement: Placement = .inline
    var subtitleFont: Font = .caption
    @ViewBuilder let title: () -> Title
    @ViewBuilder let accessories: () -> Accessories

    var body: some View {
        HStack(spacing: 8) {
            switch placement {
            case .inline:
                title()
                subtitleView
            case .below:
                VStack(alignment: .leading, spacing: 2) {
                    title()
                    subtitleView
                }
            }
            Spacer(minLength: 2)
            accessories()
        }
    }

    @ViewBuilder private var subtitleView: some View {
        if let subtitle, !subtitle.isEmpty {
            Text(verbatim: subtitle).font(subtitleFont).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

struct ResultRowAccessory<Icon: View>: View {
    let text: String?
    let help: String?
    var tint: Color? = nil
    var isTag = false
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        HStack(spacing: 3) {
            icon()
            if let text { Text(verbatim: text).font(.caption).lineLimit(1) }
        }
        .foregroundStyle(tint ?? Color.secondary)
        .padding(.horizontal, isTag ? 6 : 0)
        .padding(.vertical, isTag ? 2 : 0)
        .background(isTag ? (tint ?? Color.secondary).opacity(0.14) : Color.clear, in: Capsule())
        .help(help ?? text ?? "")
    }
}

/// Compact activity indication while the previously published results remain usable.
struct ResultContentLoadingLabel: View {
    var title = "正在载入结果…"

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }
}

struct ResultListLoadingRow: View {
    var body: some View {
        ResultListRow(selected: false) {
            Image(systemName: "doc.text").foregroundStyle(.tertiary)
        } content: {
            Text("载入中").font(VisualStyle.rowText).redacted(reason: .placeholder)
        }
        .accessibilityHidden(true)
    }
}

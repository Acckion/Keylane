import SwiftUI
import KeylaneCore
import UniformTypeIdentifiers

struct ResultFilterOption: Identifiable {
    let id: String
    let title: String
    let symbol: String
    var help: String? = nil
    var iconPath: String? = nil
    var subtitle: String? = nil
    var artwork: NSImage? = nil
    var customIcon: AnyView? = nil
    var destructive = false
    var keywords: [String] = []
    var sectionTitle: String? = nil
    var separatesFollowingGroup = false
    static let clipboard: [Self] = [
        .init(id: "all", title: "全部类型", symbol: "list.bullet"),
        .init(id: "text", title: "仅文字", symbol: "textformat"),
        .init(id: "image", title: "仅图片", symbol: "photo"),
        .init(id: "files", title: "仅文件", symbol: "doc"),
        .init(id: "link", title: "仅链接", symbol: "link"),
        .init(id: "email", title: "仅邮箱", symbol: "at"),
        .init(id: "color", title: "仅颜色", symbol: "eyedropper")
    ]
    static let files: [Self] = [
        .init(id: "all", title: "全部类型", symbol: "list.bullet"),
        .init(id: "folder", title: "文件夹", symbol: "folder"),
        .init(id: "file", title: "文件", symbol: "doc"),
        .init(id: "archive", title: "压缩包", symbol: "shippingbox"),
        .init(id: "document", title: "文稿", symbol: "doc.text"),
        .init(id: "image", title: "图片", symbol: "photo"),
        .init(id: "audio", title: "音频", symbol: "music.note"),
        .init(id: "video", title: "视频", symbol: "film")
    ]
}

/// Shared searchable type selector for secondary screens.
struct ResultTypeFilter: View {
    @Binding var selection: String
    let options: [ResultFilterOption]
    @Binding var open: Bool
    var navigation = "arrows"
    var width: CGFloat = 138
    var searchPlaceholder = "搜索类型…"
    var emptyTitle = "没有匹配类型"
    var maximumVisibleRows = 8
    var shortcut: KeyEquivalent? = nil
    var filtersLocally = true
    var showsProgress = false
    var onQueryChanged: ((String) -> Void)? = nil
    @State private var query = ""
    private var current: ResultFilterOption { options.first { $0.id == selection } ?? ResultFilterOption(id: "all", title: "全部类型", symbol: "list.bullet") }
    private var matches: [ResultFilterOption] { filtersLocally ? ResultFilterPanel.matches(options, query: query) : options }
    var body: some View {
        ZStack(alignment: .topTrailing) {
            if open {
                ResultFilterPanel(selection: selection, options: matches, query: $query,
                                  searchPlaceholder: searchPlaceholder, emptyTitle: emptyTitle, navigation: navigation,
                                  maximumVisibleRows: maximumVisibleRows, showsProgress: showsProgress, choose: { open = false; selection = $0.id }, dismiss: { open = false })
                    .transition(.opacity)
            } else {
                LauncherHeaderMenuButton(title: current.title, symbol: current.symbol, width: width,
                                         accessibilityTitle: "筛选：\(current.title)", icon: current.customIcon, action: toggle)
                .transition(.opacity)
            }
        }
        .frame(width: open ? 220 : width,
               height: open ? 62 + ResultFilterPanel.rowsHeight(matches, limit: maximumVisibleRows) : VisualStyle.launcherControlDiameter,
               alignment: .topTrailing)
        .onChange(of: query) { _, query in onQueryChanged?(query) }
        .modifier(LauncherMenuSurface(open: open))
        .background {
            if let shortcut {
                Button("", action: toggle)
                    .keyboardShortcut(shortcut, modifiers: .command)
                    .hidden().accessibilityHidden(true)
            }
        }
    }

    private func toggle() {
        if !open { query = "" }
        open.toggle()
    }
}

struct LauncherHeaderMenuButton: View {
    let title: String
    let symbol: String
    var width: CGFloat? = nil
    var accessibilityTitle: String? = nil
    var icon: AnyView? = nil
    let action: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if let width {
            button.frame(width: width)
        } else {
            button.fixedSize(horizontal: true, vertical: false)
        }
    }

    private var button: some View {
        NativeHoverButton(title: accessibilityTitle ?? title, action: action) {
            HStack(spacing: 9) {
                if let icon { icon } else { Image(systemName: symbol) }
                Text(title).lineLimit(1).frame(maxWidth: width == nil ? 160 : nil)
                Image(systemName: "chevron.down").font(.system(size: 12, weight: .semibold))
            }
            .padding(.horizontal, width == nil ? 12 : 0)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(Color.primary.opacity(contrast == .increased ? 1 : 0.8))
        }
        .frame(height: VisualStyle.launcherControlDiameter)
    }
}

struct ResultFilterPanel: View {
    let selection: String
    let options: [ResultFilterOption]
    @Binding var query: String
    let searchPlaceholder: String
    var emptyTitle = "没有匹配类型"
    var navigation = "arrows"
    var width: CGFloat = 220
    var maximumVisibleRows = 8
    var showsProgress = false
    let choose: (ResultFilterOption) -> Void
    let dismiss: () -> Void
    @State private var highlighted = 0
    @State private var selectionReset = 0

    static func rowsHeight(_ options: [ResultFilterOption], limit: Int) -> CGFloat {
        let visible = options.prefix(limit)
        let separators = visible.dropLast().filter(\.separatesFollowingGroup).count
        let headings = visible.indices.filter { showsHeading(options, at: $0) }.count
        // Short menus should fit their section headings. Long menus scroll
        // within the existing row budget, even with a heading before each row.
        let height = max(1, visible.count) * 43 + headings * 22
        return CGFloat(min(height, max(1, limit) * 43) + separators * 16)
    }

    private static func showsHeading(_ options: [ResultFilterOption], at index: Int) -> Bool {
        guard let title = options[index].sectionTitle, !title.isEmpty else { return false }
        return index == 0 || options[index - 1].sectionTitle != title
    }

    static func matches(_ options: [ResultFilterOption], query: String) -> [ResultFilterOption] {
        options.filter {
            query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query)
                || $0.keywords.contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                SearchField(text: $query, placeholder: searchPlaceholder, focusToken: 0, compact: true,
                            navigation: navigation, submit: {
                                if options.indices.contains(highlighted) { activate(options[highlighted]) }
                            }, move: { delta in
                                highlighted = NavigationBounds.move(highlighted, by: delta, count: options.count)
                                if options.indices.contains(highlighted) { proxy.scrollTo(options[highlighted].id) }
                            }, escape: dismiss)
                    .padding(14)
                    .onChange(of: query) { _, _ in
                        highlighted = 0
                        if let first = options.first { proxy.scrollTo(first.id, anchor: .top) }
                    }
                Divider()
                if showsProgress { ProgressView().controlSize(.small).padding(.top, 4) }
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                            if let section = option.sectionTitle, Self.showsHeading(options, at: index) {
                                Text(section).font(VisualStyle.sectionText).foregroundStyle(.secondary).lineLimit(1)
                                    .frame(height: 19)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            LauncherMenuRow(title: option.title, symbol: option.symbol, selected: highlighted == index,
                                            style: .filter, destructive: option.destructive, artwork: option.artwork,
                                            iconPath: option.iconPath, customIcon: option.customIcon,
                                            activate: { activate(option) }, highlight: { highlighted = index }) {
                                if let help = option.help {
                                    Image(systemName: "info.circle").help(help).accessibilityLabel(help)
                                } else if let subtitle = option.subtitle {
                                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                                        .lineLimit(1).truncationMode(.middle)
                                        .frame(maxWidth: width / 2, alignment: .trailing)
                                } else if selection == option.id { Image(systemName: "checkmark").font(.caption) }
                            }.id(option.id)
                            if option.separatesFollowingGroup && index + 1 < options.count {
                                Divider().padding(.vertical, 6)
                            }
                        }
                        if options.isEmpty { Text(emptyTitle).foregroundStyle(.secondary).padding(14) }
                    }.padding(8)
                }.frame(height: Self.rowsHeight(options, limit: maximumVisibleRows) + 16)
                    .onAppear {
                        if let index = options.firstIndex(where: { $0.id == selection }) {
                            highlighted = index
                            proxy.scrollTo(selection)
                        }
                    }
            }.frame(width: width, alignment: .top)
                .onChange(of: options.map(\.id)) { previous, current in
                    let previousID = previous.indices.contains(highlighted) ? previous[highlighted] : nil
                    highlighted = min(highlighted, max(0, current.count - 1))
                    if current.indices.contains(highlighted), previousID != current[highlighted] {
                        proxy.scrollTo(current[highlighted])
                    }
                }
                .onChange(of: selectionReset) { _, _ in
                    // Use the updated options after the selected item is removed.
                    if let first = options.first { proxy.scrollTo(first.id, anchor: .top) }
                }
        }
    }

    private func activate(_ option: ResultFilterOption) {
        // Multi-select callers keep the panel mounted and may remove this row.
        // Reset the index actually used by its keyboard navigation, even when
        // the empty query remains unchanged after a selection.
        highlighted = 0
        selectionReset &+= 1
        choose(option)
    }
}

enum FileResultTypeFilter {
    static func includes(_ file: SpotlightFile, selection: String) -> Bool {
        if selection == "all" { return true }
        if selection == "folder" { return file.isDirectory }
        if selection == "file" { return !file.isDirectory }
        guard !file.isDirectory, let type = file.contentType else { return false }
        switch selection {
        case "archive": return type.conforms(to: .archive)
        case "document": return type.conforms(to: .text) || type.conforms(to: .pdf) || type.conforms(to: .compositeContent)
        case "image": return type.conforms(to: .image)
        case "audio": return type.conforms(to: .audio)
        case "video": return type.conforms(to: .movie)
        default: return true
        }
    }
}


/// Menu entries share pointer, keyboard and accessibility selection behavior.
struct LauncherMenuRow<Trailing: View>: View {
    enum Style { case action, filter }

    let title: String
    let symbol: String
    let selected: Bool
    var style: Style = .action
    var enabled = true
    var destructive = false
    var compact = false
    var artwork: NSImage? = nil
    var iconPath: String? = nil
    var customIcon: AnyView? = nil
    let activate: () -> Void
    let highlight: () -> Void
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        Button(action: activate) {
            HStack(spacing: style == .action ? VisualStyle.actionSpacing : 11) {
                if customIcon != nil || artwork != nil || iconPath != nil || !symbol.isEmpty {
                    Group {
                        if let customIcon { customIcon }
                        else if let iconPath { WorkspaceItemIcon(path: iconPath).frame(width: 18, height: 18) }
                        else if let artwork { Image(nsImage: artwork).resizable().scaledToFit().frame(width: 18, height: 18) }
                        else { Image(systemName: symbol).font(compact ? .system(size: 12) : VisualStyle.actionSymbol).symbolRenderingMode(.monochrome) }
                    }
                    .frame(width: style == .action ? VisualStyle.actionIconWidth : 20, height: 20)
                }
                Text(title).font(compact ? .system(size: 12) : VisualStyle.rowText)
                Spacer()
                trailing()
            }
            .padding(.horizontal, style == .action ? 11 : 10)
            .frame(height: compact ? 30 : (style == .action ? 39 : 40))
            .background {
                if selected { RoundedRectangle(cornerRadius: VisualStyle.selectionRadius).fill(ThemeSelectionStyle(normalOpacity: 0.12, increasedOpacity: 0.24)) }
            }
            .foregroundStyle(destructive ? ThemeColorStyle(role: .red) : .text)
            .opacity(enabled ? 1 : 0.45)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { inside in if inside && enabled { highlight() } }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The same anchored surface and motion for every launcher corner menu.
struct LauncherMenuSurface: ViewModifier {
    let open: Bool
    var tint: Color? = nil
    var cornerRadius: CGFloat = 18
    @Environment(\.keylaneTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: open ? 21 : cornerRadius)
        content
            .background { if let theme, !theme.usesSystemMaterial { ThemeBackgroundView(theme: theme) } }
            .clipShape(shape)
            .glassEffect(tint.map { Glass.regular.tint($0) } ?? .regular, in: shape)
            .glassEffectTransition(.identity)
            .animation(reduceMotion ? nil : .smooth(duration: 0.20), value: open)
    }
}

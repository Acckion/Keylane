import KeylaneCore
import SwiftUI

/// Shared presentation for live Launcher actions and the isolated theme preview.
/// Hosts own command validation, selection and execution; this view owns no services.
struct LauncherActionListPanel: View {
    static let width: CGFloat = 345
    let title: String
    var back: (() -> Void)? = nil
    var isLoading = false
    let items: [LauncherAction]
    var rowLimit: Int? = nil
    let selectedID: String?
    @Binding var query: String
    let focusToken: Int
    let wantsFocus: Bool
    var navigation = "arrows"
    let activate: (String) -> Void
    let highlight: (String) -> Void
    let submit: () -> Void
    let move: (Int) -> Void
    let escape: () -> Void
    let forward: () -> Void
    let reconcile: ([String]) -> Void

    static func matching(_ items: [LauncherAction], query: String, filtersLocally: Bool) -> [LauncherAction] {
        guard filtersLocally, !query.isEmpty else { return items }
        return items.filter { $0.title.localizedCaseInsensitiveContains(query)
            || $0.value?.localizedCaseInsensitiveContains(query) == true }
    }

    static func rowsHeight(_ items: [LauncherAction], limit: Int? = nil) -> CGFloat {
        guard !items.isEmpty else { return 48 }
        let visible = items.prefix(max(1, limit ?? items.count))
        let headers = visible.enumerated().reduce(CGFloat.zero) { result, pair in
            let (index, item) = pair
            guard index == 0 || visible[visible.index(visible.startIndex, offsetBy: index - 1)].group != item.group else { return result }
            if item.sectionTitle?.isEmpty == false { return result + 24 }
            return result + (index == 0 ? 0 : 9)
        }
        return min(320, CGFloat(visible.count * 39) + headers)
    }
    var body: some View {
        LauncherActionMenuPanel(title: title, back: back) {
            if items.isEmpty {
                Text("没有匹配的操作").font(.caption).foregroundStyle(.secondary).padding(16)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                // Keep a section heading and its first action in one scroll target.
                                VStack(spacing: 0) {
                                    if index == 0 || items[index - 1].group != item.group {
                                        if let title = item.sectionTitle, !title.isEmpty {
                                            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).frame(height: 24)
                                                .accessibilityAddTraits(.isHeader)
                                        } else if index > 0 { Divider().padding(.horizontal, 16).frame(height: 9) }
                                    }
                                    LauncherMenuRow(title: item.title, symbol: item.icon, selected: item.id == selectedID,
                                                    enabled: item.enabled, destructive: item.destructive, artwork: item.artwork, artworkView: item.artworkView,
                                                    activate: { activate(item.id) }, highlight: { highlight(item.id) }) {
                                        if let value = item.value { Text(value).font(VisualStyle.rowText).foregroundStyle(.secondary).lineLimit(1).help(value) }
                                        if !item.displayedKeys.isEmpty { Keycaps(keys: item.displayedKeys) }
                                        if item.submenu != nil && item.displayedKeys.isEmpty { Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary) }
                                    }.padding(.horizontal, 8)
                                }.id(item.id)
                            }
                        }
                    }.scrollIndicators(.automatic).frame(height: Self.rowsHeight(items, limit: rowLimit))
                        .onChange(of: LauncherActionSelection.ScrollRequest(
                            query: query, ids: items.map(\.id), selectedID: selectedID
                        ), initial: true) { _, request in
                            if let id = request.target { proxy.scrollTo(id) }
                        }
                }
            }
        } search: {
            HStack(spacing: 8) {
                SearchField(text: $query, placeholder: "搜索操作…", focusToken: focusToken, wantsFocus: wantsFocus, compact: true,
                            navigation: navigation, submit: submit, move: move, escape: escape, back: escape, forward: forward)
                if isLoading {
                    ProgressView().controlSize(.small).accessibilityLabel("正在加载操作")
                }
            }.onChange(of: items.filter(\.enabled).map(\.id), initial: true) { _, ids in reconcile(ids) }
        }
    }
}

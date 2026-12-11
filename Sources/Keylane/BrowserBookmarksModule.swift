import AppKit
import Combine
import KeylaneCore
import SwiftUI

enum BrowserBookmarksModule {
    static func make(model: Model) -> LauncherModule {
        let id = "keylane.browser-bookmarks"
        let pageID = PageID(rawValue: "BrowserBookmarks")
        let controller = BrowserBookmarksController()
        let command = LauncherModule.Command(declaration: .init(id: .init(rawValue: "search-browser-bookmarks"),
            title: "搜索浏览器书签", detail: "Safari、Chrome 和 Edge", symbol: "bookmark",
            keywords: ["Search Bookmarks", "Browser Bookmarks", "Safari", "Chrome", "Edge", "收藏夹"],
            destination: .page(pageID), settingsPage: id))
        let refresh = LauncherAction(id: "bookmarks-refresh", title: "刷新书签", icon: "arrow.clockwise",
                                     shortcut: .init("r", modifiers: .command), perform: controller.refresh)
        let page = LauncherPage(id: pageID, placeholder: "搜索标题、网址或文件夹…", badge: ("浏览器书签", "bookmark"),
            contentPlacement: .underChrome, content: { AnyView(BrowserBookmarksView(controller: controller)) },
            queryChanged: { controller.query = $0 }, leave: controller.close,
            move: controller.move,
            actionSelectionID: { controller.selected?.id }, actionContextTitle: { controller.selected?.title },
            updates: ViewObservation.changes(controller.$selection),
            enter: { controller.query = $0; controller.refresh(); return nil }, resume: controller.refresh,
            typeFilterWidth: 120,
            typeFilter: { [weak model] open in
                AnyView(ResultTypeFilter(selection: Binding(get: { controller.browserFilter }, set: { controller.browserFilter = $0 }),
                    options: [.init(id: "", title: "全部浏览器", symbol: "globe")] + BookmarkBrowser.allCases.map {
                        .init(id: $0.rawValue, title: $0.rawValue, symbol: "globe")
                    }, open: open, navigation: model?.navigation ?? "arrows", width: 120, searchPlaceholder: "搜索浏览器…",
                    emptyTitle: "没有匹配的浏览器", shortcut: "p"))
            }, badgeActions: { [refresh] }, actionShortcutsEnabled: true,
            actionSnapshot: {
                if let bookmark = controller.selected {
                    let open = LauncherAction(id: "bookmark-open", title: "在 \(bookmark.browser.rawValue) 中打开",
                        icon: "arrow.up.forward.app", perform: { controller.open(expectedID: bookmark.id) })
                    let copy = LauncherAction(id: "bookmark-copy-url", title: "复制网址", icon: "doc.on.doc",
                        shortcut: .init("c", modifiers: .command), perform: { controller.copy(expectedID: bookmark.id) })
                    return .init(primary: open, items: [open, copy, refresh], showsEmptyMenu: true)
                }
                return .init(primary: .init(id: "bookmark-open", title: "打开书签", icon: "arrow.up.forward.app", enabled: false),
                             items: [refresh], showsEmptyMenu: true)
            })
        return .init(id: .init(rawValue: id), title: "浏览器书签", symbol: "bookmark", commands: [command], pages: [page],
                     services: [.init(start: {}, stop: controller.close)])
    }
}

private final class BrowserBookmarksController: ObservableObject {
    @Published var query = "" { didSet { if query != oldValue { updateResults(reset: true) } } }
    @Published var browserFilter = "" { didSet { if browserFilter != oldValue { updateResults(reset: true) } } }
    @Published private(set) var selection = BrowserBookmarkSelection()
    var results: [BrowserBookmark] { selection.results }
    @Published private(set) var issues: [BookmarkBrowser: BrowserBookmarkCatalog.Issue] = [:]
    @Published private(set) var loading = false
    private var hasLoaded = false
    private var catalog = BrowserBookmarkCatalog()
    private var refreshTask: Task<Void, Never>?
    var selected: BrowserBookmark? { selection.target() }

    func refresh() {
        refreshTask?.cancel()
        loading = true
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library", isDirectory: true)
        let read = Task.detached(priority: .utility) { BrowserBookmarkCatalog.load(library: library) }
        refreshTask = Task { @MainActor [weak self] in
            let catalog = await withTaskCancellationHandler(operation: { await read.value }, onCancel: { read.cancel() })
            guard !Task.isCancelled, let self else { return }
            self.catalog = catalog
            self.issues = catalog.issues
            self.updateResults(reset: !self.hasLoaded)
            self.hasLoaded = true
            self.loading = false
            self.refreshTask = nil
        }
    }

    func close() {
        refreshTask?.cancel()
        refreshTask = nil
        catalog = .init()
        selection = .init()
        hasLoaded = false
        issues = [:]
        loading = false
    }

    private func updateResults(reset: Bool) {
        let matches = catalog.search(query, browser: BookmarkBrowser(rawValue: browserFilter))
        selection.replace(with: matches, reset: reset)
    }

    func select(_ id: String) { selection.select(id) }
    func move(_ delta: Int) { selection.move(delta) }

    func open(expectedID: String? = nil) {
        guard let bookmark = selection.target(expectedID: expectedID) else { return }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bookmark.browser.bundleIdentifier) else {
            (NSApp.delegate as? Delegate)?.showLauncherFeedback("找不到 \(bookmark.browser.rawValue)", style: .failure)
            return
        }
        (NSApp.delegate as? Delegate)?.hideLauncher()
        NSWorkspace.shared.open([bookmark.url], withApplicationAt: app, configuration: .init()) { _, error in
            if error != nil {
                DispatchQueue.main.async {
                    (NSApp.delegate as? Delegate)?.showLauncherFeedback("无法打开书签", style: .failure)
                }
            }
        }
    }

    func copy(expectedID: String) {
        guard let bookmark = selection.target(expectedID: expectedID) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(bookmark.url.absoluteString, forType: .string)
        (NSApp.delegate as? Delegate)?.showLauncherFeedback("已复制网址", style: .success)
    }
}

struct BrowserBookmarkPresentation {
    enum State: Equatable { case loading, failure, empty, results }
    let state: State
    let notices: [String]

    init(loading: Bool, resultCount: Int, issues: [BookmarkBrowser: BrowserBookmarkCatalog.Issue], filter: String) {
        notices = BookmarkBrowser.allCases.compactMap { browser in
            if !filter.isEmpty, filter != browser.rawValue { return nil }
            switch issues[browser] {
            case .permission where browser == .safari:
                return "无法读取 Safari。请在系统设置 → 隐私与安全性 → 完全磁盘访问权限中允许 Keylane，再刷新书签。"
            case .permission: return "没有权限读取 \(browser.rawValue) 的书签。"
            case .unreadable: return "\(browser.rawValue) 的书签无法读取，可稍后刷新。"
            case .encrypted: return "\(browser.rawValue) 的一部分书签仅存于浏览器加密库，Keylane 无法读取。"
            case nil: return nil
            }
        }
        if resultCount > 0 { state = .results }
        else if loading { state = .loading }
        else if !notices.isEmpty { state = .failure }
        else { state = .empty }
    }
}

private struct BrowserBookmarksView: View {
    @ObservedObject var controller: BrowserBookmarksController

    private var presentation: BrowserBookmarkPresentation {
        .init(loading: controller.loading, resultCount: controller.results.count,
              issues: controller.issues, filter: controller.browserFilter)
    }

    private var notices: [String] {
        presentation.notices
    }

    var body: some View {
        let selected = controller.selected
        ResultDetailLayout(hasResults: !controller.results.isEmpty) {
            VStack(spacing: 0) {
                if !notices.isEmpty {
                    Text(notices.joined(separator: "\n")).font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }
                SelectableResultList(selection: selected?.id, query: controller.query, firstResult: controller.results.first?.id) {
                    ForEach(controller.results) { row in
                        ResultListButton(id: row.id, action: { controller.select(row.id) }) {
                            ResultListRow(selected: row.id == selected?.id) {
                                SettingsIcon(symbol: "bookmark")
                            } content: {
                                ResultRowText(
                                    subtitle: [row.browser.rawValue, row.profile, row.folder.isEmpty ? row.url.host : row.folder]
                                        .compactMap { $0 }.joined(separator: " · "),
                                    placement: .below
                                ) {
                                    HighlightedResultText(text: row.title, query: controller.query)
                                        .font(VisualStyle.rowText).lineLimit(1)
                                } accessories: {
                                    EmptyView()
                                }
                            }
                        }
                    }
                }
            }
        } detail: {
            if let row = selected {
                ResultDetailPane { _ in
                    Text(row.url.absoluteString).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                } information: {
                    DetailInformationSection(rows: [
                        .init(title: "浏览器", value: row.browser.rawValue),
                        .init(title: "用户配置", value: row.profile ?? "—"),
                        .init(title: "文件夹", value: row.folder.isEmpty ? "—" : row.folder)
                    ])
                }.id(row.id)
            }
        } emptyState: {
            ResultContentStatus(kind: presentation.state == .loading ? .loading : presentation.state == .failure ? .failure : .empty,
                title: presentation.state == .loading ? "正在读取书签…" : presentation.state == .failure ? "无法完整读取书签" : "没有匹配的书签",
                message: presentation.state == .loading || notices.isEmpty ? nil : notices.joined(separator: "\n"),
                action: presentation.state == .failure ? .init(title: "刷新书签", perform: controller.refresh) : nil)
        }
    }
}

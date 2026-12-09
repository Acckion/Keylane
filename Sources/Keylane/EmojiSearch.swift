import AppKit
import KeylaneCore
import SwiftUI

struct EmojiItem: Identifiable, Sendable {
    let glyph: String
    let category: String
    let english: String
    let chinese: String
    let searchTerms: String

    var id: String { glyph }
    var title: String { EmojiCatalog.usesChinese && !chinese.isEmpty ? chinese : english }
}

enum EmojiCatalog {
    static let usesChinese = Locale.preferredLanguages.first?.hasPrefix("zh") ?? false

    static let categories: [ResultFilterOption] = [
        option("all", "全部分类", "All Categories", "square.grid.3x3"),
        option("people", "笑脸与人物", "Smileys & People", "face.smiling"),
        option("nature", "动物与自然", "Animals & Nature", "leaf"),
        option("food", "食物与饮料", "Food & Drink", "fork.knife"),
        option("travel", "旅行与地点", "Travel & Places", "airplane"),
        option("activity", "活动", "Activities", "figure.run"),
        option("objects", "物品", "Objects", "lightbulb"),
        option("emoji-symbols", "表情符号", "Emoji Symbols", "heart"),
        option("flags", "旗帜", "Flags", "flag"),
        option("greek", "希腊字母", "Greek Letters", "character"),
        option("math", "数学符号", "Math Symbols", "function"),
        option("arrows", "箭头", "Arrows", "arrow.right"),
        option("currency", "货币", "Currency", "dollarsign"),
        option("punctuation", "标点", "Punctuation", "textformat"),
        option("keyboard", "键盘符号", "Keyboard Symbols", "keyboard")
    ]

    static func label(_ chinese: String, _ english: String) -> String { usesChinese ? chinese : english }

    private static func option(_ id: String, _ chinese: String, _ english: String, _ symbol: String) -> ResultFilterOption {
        ResultFilterOption(id: id, title: label(chinese, english), symbol: symbol)
    }

    static func load() throws -> [EmojiItem] {
        var url = Bundle.main.url(forResource: "EmojiCatalog", withExtension: "tsv")
        #if DEBUG
        if url == nil {
            url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Resources/EmojiCatalog.tsv")
        }
        #endif
        guard let url else { throw CocoaError(.fileNoSuchFile) }
        let data = try String(contentsOf: url, encoding: .utf8)
        let items = data.split(separator: "\n").compactMap { line -> EmojiItem? in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard (3...5).contains(fields.count) else { return nil }
            return EmojiItem(glyph: String(fields[1]), category: String(fields[0]),
                            english: String(fields[2]), chinese: fields.count >= 4 ? String(fields[3]) : "",
                            searchTerms: fields.dropFirst(2).joined(separator: " ").lowercased())
        }
        guard !items.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        return items
    }
}

final class EmojiSearchController: ObservableObject {
    static let pageID = PageID(rawValue: "Emoji")
    static let columnCounts = 6...10
    enum PrimaryAction: String, CaseIterable {
        case paste, copy
        var title: String {
            self == .paste ? EmojiCatalog.label("粘贴到当前应用", "Paste to Active App")
                : EmojiCatalog.label("复制到剪贴板", "Copy to Clipboard")
        }
    }
    static let skinTones = ["✋", "✋🏻", "✋🏼", "✋🏽", "✋🏾", "✋🏿"]

    @Published var columns: Int { didSet { defaults.set(columns, forKey: "emojiColumns") } }
    @Published var primaryAction: PrimaryAction { didSet { defaults.set(primaryAction.rawValue, forKey: "emojiPrimaryAction") } }
    @Published var skinTone: Int { didSet { defaults.set(skinTone, forKey: "emojiSkinTone") } }
    @Published var disablesInlinePicker: Bool { didSet { defaults.set(disablesInlinePicker, forKey: "emojiDisablesInlinePicker") } }
    private static let recentsKey = "emojiRecentUsage"

    @Published private(set) var sections: [ResultGridSection<EmojiItem>] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isSearching = false
    @Published private(set) var loadFailed = false
    @Published var selection: ResultGridSelection<String>?
    @Published var category = "all" { didSet { if oldValue != category { refresh() } } }
    var query = "" { didSet { if oldValue != query { refresh() } } }

    private var loadTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var searchRevision = 0
    private var active = false
    private var items: [EmojiItem] = []
    private var grouped: [String: [EmojiItem]] = [:]
    private var itemsByID: [String: EmojiItem] = [:]
    private let defaults: UserDefaults
    private var history: [String: Int]
    private struct AIRecommendation { let ids: [String]; let expires: Date }
    private var aiCache: [String: AIRecommendation] = [:]
    private var aiCacheOrder: [String] = []
    private var aiModelIdentity = ""
    private var catalogGeneration = UUID()
    var aiCatalog: [EmojiItem] { items }
    func setAIModelIdentity(_ identity: String) {
        guard identity != aiModelIdentity else { return }
        aiModelIdentity = identity; aiCache = [:]; aiCacheOrder = []
        refresh()
    }
    @MainActor func loadForAI() async throws {
        guard items.isEmpty else { return }
        let generation = catalogGeneration
        let loaded = try await Task.detached(priority: .userInitiated) { try EmojiCatalog.load() }.value
        try Task.checkCancellation()
        guard generation == catalogGeneration else { throw CancellationError() }
        installCatalog(loaded)
    }
    private func aiKey(_ query: String) -> String { aiModelIdentity + "\u{1f}" + category + "\u{1f}" + query.trimmingCharacters(in: .whitespacesAndNewlines) }
    func showAIRecommendations(_ result: String, description: String, now: Date = .now) throws {
        let allowed = Set(items.filter { category == "all" || $0.category == category }.map(\.glyph))
        let ids = try EmojiAIResult.glyphs(result, allowed: allowed)
        let key = aiKey(description)
        aiCache[key] = .init(ids: ids, expires: now.addingTimeInterval(900))
        aiCacheOrder.removeAll { $0 == key }; aiCacheOrder.append(key)
        while aiCacheOrder.count > 20 { aiCache.removeValue(forKey: aiCacheOrder.removeFirst()) }
        refresh()
    }
    private func recommendations(now: Date = .now) -> [EmojiItem] {
        guard let cached = aiCache[aiKey(query)], cached.expires > now else { return [] }
        return cached.ids.compactMap { itemsByID[$0] }.filter { category == "all" || $0.category == category }
    }
    private func withAIRecommendations(_ groups: [ResultGridSection<EmojiItem>]) -> [ResultGridSection<EmojiItem>] {
        let ai = recommendations()
        guard !ai.isEmpty else { return groups }
        let ids = Set(ai.map(\.id))
        return [.init(id: "ai-results", title: EmojiCatalog.label("AI 推荐", "AI Suggestions"), items: ai)] + groups.compactMap { group in
            let remaining = group.items.filter { !ids.contains($0.id) }
            return remaining.isEmpty ? nil : .init(id: group.id, title: group.title, items: remaining)
        }
    }
    private var pendingSelection: ResultGridSelection<String>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let savedColumns = defaults.integer(forKey: "emojiColumns")
        columns = Self.columnCounts.contains(savedColumns) ? savedColumns : 8
        primaryAction = PrimaryAction(rawValue: defaults.string(forKey: "emojiPrimaryAction") ?? "") ?? .paste
        let savedTone = defaults.integer(forKey: "emojiSkinTone")
        skinTone = Self.skinTones.indices.contains(savedTone) ? savedTone : 0
        disablesInlinePicker = defaults.bool(forKey: "emojiDisablesInlinePicker")
        history = defaults.dictionary(forKey: Self.recentsKey) as? [String: Int] ?? [:]
    }

    var selected: EmojiItem? {
        guard active, let selection else { return nil }
        return sections.first { $0.id == selection.sectionID }?.items.first { $0.id == selection.itemID }
    }

    func start() {
        active = true
        if !items.isEmpty { refresh(); return }
        guard !isLoading else { return }
        isLoading = true
        loadFailed = false
        loadTask = Task.detached(priority: .userInitiated) { [weak self] in
            let loaded = try? EmojiCatalog.load()
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.loadTask = nil
                self.isLoading = false
                guard let loaded else { self.loadFailed = true; return }
                self.installCatalog(loaded)
                self.refresh()
            }
        }
    }

    /// Both explicit AI preparation and normal browsing populate the same enriched search state.
    @MainActor private func installCatalog(_ loaded: [EmojiItem]) {
        let keywords = defaults.dictionary(forKey: "emojiCustomKeywords") as? [String: [String]] ?? [:]
        let enriched = loaded.map { item in
            EmojiItem(glyph: item.glyph, category: item.category, english: item.english, chinese: item.chinese,
                      searchTerms: item.searchTerms + " " + (keywords[item.glyph] ?? []).joined(separator: " ").lowercased())
        }
        items = enriched
        grouped = Dictionary(grouping: enriched, by: \.category)
        itemsByID = Dictionary(enriched.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func copy(_ item: EmojiItem, to pasteboard: NSPasteboard = .general) -> Int? {
        guard active, selected?.id == item.id else { return nil }
        pasteboard.clearContents()
        guard pasteboard.setString(glyph(for: item), forType: .string) else { return nil }
        recordUse(item)
        return pasteboard.changeCount
    }

    func glyph(for item: EmojiItem) -> String {
        Self.glyph(for: item, tone: skinTone, isAvailable: { itemsByID[$0] != nil })
    }

    static func glyph(for item: EmojiItem, tone: Int, isAvailable: (String) -> Bool) -> String {
        guard tone > 0, let modifier = UnicodeScalar(0x1F3FA + tone),
              !item.glyph.unicodeScalars.contains(where: { (0x1F3FB...0x1F3FF).contains($0.value) }),
              let first = item.glyph.unicodeScalars.first else { return item.glyph }
        let remaining = item.glyph.unicodeScalars.dropFirst()
        let suffix = remaining.first?.value == 0xFE0F ? remaining.dropFirst() : remaining
        let candidate = String(first) + String(modifier) + String(String.UnicodeScalarView(suffix))
        return isAvailable(candidate) ? candidate : item.glyph
    }

    private func recordUse(_ item: EmojiItem) {
        history[item.id, default: 0] += 1
        defaults.set(history, forKey: Self.recentsKey)
        if query.split(whereSeparator: \.isWhitespace).isEmpty { refresh() }
    }

    func move(_ delta: Int, vertical: Bool) {
        let next = selection?.moving(delta, vertical: vertical, columns: columns, in: sections)
        if next != selection { selection = next }
    }

    func stop() {
        active = false
        cancelSearch()
    }

    func releaseCatalog() {
        catalogGeneration = UUID(); aiCache = [:]; aiCacheOrder = []
        stop()
        loadTask?.cancel()
        loadTask = nil
        isLoading = false
        loadFailed = false
        sections = []
        selection = nil
        items = []
        grouped = [:]
        itemsByID = [:]
        pendingSelection = nil
        query = ""
    }

    private func cancelSearch() {
        searchRevision &+= 1
        searchTask?.cancel()
        searchTask = nil
        if isSearching { isSearching = false }
    }

    private func refresh() {
        guard active else { return }
        let priorSelection = selection ?? pendingSelection
        cancelSearch()
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace)
        let groups = EmojiCatalog.categories.dropFirst().filter { category == "all" || category == $0.id }
        var updated: [ResultGridSection<EmojiItem>] = []
        if terms.isEmpty && category == "all" {
            let used = history.keys.sorted {
                let left = history[$0, default: 0], right = history[$1, default: 0]
                return left == right ? $0 < $1 : left > right
            }.compactMap { itemsByID[$0] }
            let suggestions = ["β", "λ", "😄", "😁", "😂", "😊", "😍", "😘", "☺️", "😜", "🤔", "😒", "😔", "😳", "😭", "❤️"]
                .compactMap { itemsByID[$0] }
            let first = used.isEmpty ? suggestions : Array(used.prefix(16))
            if !first.isEmpty {
                updated.append(.init(id: "frequent", title: used.isEmpty ? EmojiCatalog.label("推荐", "Suggested")
                                     : EmojiCatalog.label("常用", "Frequently Used"), items: first))
            }
        }
        if terms.isEmpty {
            for group in groups {
                if let matches = grouped[group.id], !matches.isEmpty {
                    updated.append(.init(id: group.id, title: group.title, items: matches))
                }
            }
        } else {
            let enabled = Set(groups.map(\.id))
            let phrase = terms.joined(separator: " ")
            let candidates = items
            let terms = terms.map(String.init)
            let revision = searchRevision
            pendingSelection = priorSelection
            // Drop the old selection immediately so Return cannot activate a stale result.
            publish([], retaining: nil)
            guard !candidates.isEmpty else { return }
            isSearching = true
            searchTask = Task.detached(priority: .userInitiated) { [weak self] in
                let ranked = Self.rank(candidates, categories: enabled, phrase: phrase, terms: terms)
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.active, self.searchRevision == revision else { return }
                    let updated: [ResultGridSection<EmojiItem>] = ranked.isEmpty ? [] : [
                        .init(id: "results", title: EmojiCatalog.label("搜索结果", "Results"), items: ranked)
                    ]
                    self.pendingSelection = nil
                    self.publish(self.withAIRecommendations(updated), retaining: priorSelection)
                    self.isSearching = false
                    self.searchTask = nil
                }
            }
            return
        }
        pendingSelection = nil
        publish(withAIRecommendations(updated), retaining: priorSelection)
    }

    private func publish(_ updated: [ResultGridSection<EmojiItem>], retaining priorSelection: ResultGridSelection<String>?) {
        if !sections.isEmpty || !updated.isEmpty { sections = updated }
        let preferred = priorSelection.flatMap { previous -> ResultGridSelection<String>? in
            let section = updated.first { $0.id == previous.sectionID && $0.items.contains { $0.id == previous.itemID } }
                ?? updated.first { $0.items.contains { $0.id == previous.itemID } }
            return section.map { .init(sectionID: $0.id, itemID: previous.itemID) }
        }
        let next = ResultGridSelection.retaining(preferred, in: updated)
        if next != selection { selection = next }
    }

    private static func rank(_ items: [EmojiItem], categories: Set<String>, phrase: String, terms: [String]) -> [EmojiItem] {
        // Three stable buckets preserve the original score and catalogue ordering without sorting.
        var matches = Array(repeating: [EmojiItem](), count: 3)
        for item in items {
            if Task.isCancelled { return [] }
            guard categories.contains(item.category) else { continue }
            let english = item.english.lowercased()
            if item.glyph == phrase || english == phrase || item.chinese == phrase { matches[0].append(item) }
            else if english.hasPrefix(phrase) || item.chinese.hasPrefix(phrase) { matches[1].append(item) }
            else if terms.allSatisfy({ item.searchTerms.contains($0) || item.glyph.contains($0) }) { matches[2].append(item) }
        }
        return matches.flatMap { $0 }
    }
}

struct EmojiSearchPage: View {
    @ObservedObject var controller: EmojiSearchController
    let activate: (EmojiItem) -> Void

    var body: some View {
        ResultGrid(sections: controller.sections, selection: $controller.selection,
                   columnCount: controller.columns, itemTitle: { $0.title }, activate: activate) { item in
            ResultTileArtwork(content: .glyph(controller.glyph(for: item), size: 42))
        } emptyState: {
            Group {
                if controller.isLoading || controller.isSearching {
                    ResultContentStatus(kind: .loading, title: EmojiCatalog.label("正在加载…", "Loading…"))
                } else if controller.loadFailed {
                    ResultContentStatus(kind: .failure,
                        title: EmojiCatalog.label("符号目录加载失败", "Failed to Load Symbol Catalog"),
                        action: .init(title: EmojiCatalog.label("重新加载符号目录", "Reload Symbol Catalog"),
                                      perform: { controller.start() }))
                } else {
                    ResultContentStatus(kind: .empty,
                        title: EmojiCatalog.label("没有匹配的 Emoji 或符号", "No Matching Emoji or Symbols"),
                        customIcon: AnyView(Image(systemName: "face.smiling").font(.system(size: 48)).foregroundStyle(.secondary)))
                }
            }.padding(.top, 50)
        }
    }
}

struct EmojiInlinePicker: View {
    let controller: EmojiSearchController
    let navigation: String
    let choose: (String) -> Void
    let dismiss: () -> Void
    @State private var catalog: [EmojiItem]?
    @State private var glyphs: Set<String> = []
    @State private var query = ""

    var body: some View {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace)
        let matches = (catalog ?? []).lazy.filter { item in
            terms.allSatisfy { item.searchTerms.localizedCaseInsensitiveContains(String($0)) || item.glyph == $0 }
        }.prefix(60)
        var seen: Set<String> = []
        let options = Array(matches).compactMap { item -> ResultFilterOption? in
            let glyph = EmojiSearchController.glyph(for: item, tone: controller.skinTone, isAvailable: glyphs.contains)
            guard seen.insert(glyph).inserted else { return nil }
            return ResultFilterOption(id: glyph, title: "\(glyph)  \(item.title)", symbol: "")
        }
        let width: CGFloat = 270
        ResultFilterPanel(selection: "", options: options, query: $query,
                          searchPlaceholder: "搜索 Emoji…", emptyTitle: catalog == nil ? "正在加载…" : "没有匹配的 Emoji",
                          navigation: navigation, width: width, maximumVisibleRows: 4,
                          choose: { choose($0.id) }, dismiss: dismiss)
            .modifier(LauncherMenuSurface(open: true))
            .task {
                let loaded = await Task.detached(priority: .userInitiated) { (try? EmojiCatalog.load()) ?? [] }.value
                if !Task.isCancelled {
                    glyphs = Set(loaded.map(\.glyph))
                    catalog = loaded
                }
            }
    }
}

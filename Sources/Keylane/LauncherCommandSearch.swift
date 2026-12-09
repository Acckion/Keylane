import Foundation
import KeylaneCore

struct FallbackCommandOrder: Equatable {
    static let preferenceKey = "launcherFallbackCommandIDs"

    // An empty custom order is an explicit opt-out. No saved order follows the available catalog.
    var custom: [String]?
    var legacyFirst: String?

    init(custom: [String]? = nil, legacyFirst: String? = nil) {
        self.custom = custom
        self.legacyFirst = legacyFirst
    }

    init(preferences: UserDefaults) {
        let saved = preferences.stringArray(forKey: Self.preferenceKey)
        let legacy = preferences.string(forKey: "scriptCommands.fallback").flatMap { $0.isEmpty ? nil : $0 }
        var seen = Set<String>()
        self.init(custom: saved?.filter { !$0.isEmpty && seen.insert($0).inserted }, legacyFirst: legacy)
    }

    func ids(in catalog: [Entry]) -> [String] {
        if let custom { return custom }
        var ids = catalog.map(\.id)
        if let legacyFirst, let index = ids.firstIndex(of: legacyFirst) {
            ids.remove(at: index)
            ids.insert(legacyFirst, at: 0)
        }
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }
}

/// Owns the most recent query result on the UI thread.
final class LauncherCommandSearch {
    struct Input: Equatable {
        let query: String
        let page: PageID
        let aliases: [String: String]
        let favorites: Set<String>
        let usage: [String: Int]
        var favoriteOrder: [String] = []
        var history = SearchUsageHistory()
        var sensitivity: LauncherSearchRanking.Sensitivity = .low
        var namespace: LauncherCommandNamespace?
        var fallbackOrder = FallbackCommandOrder()
        var allowsFallback = true
        var commandKey: Self {
            var key = self
            key.allowsFallback = false
            key.fallbackOrder = FallbackCommandOrder()
            return key
        }
    }
    private var cached: (input: Input, date: Date, results: [Entry])?

    struct Diagnostics {
        var prepared = 0
        var scored = 0
        var reused = 0
        var cacheHit = false
        var duration: TimeInterval = 0
    }
    private(set) var diagnostics = Diagnostics()
    private struct Ranked {
        let entry: Entry
        let owner: ModuleID?
        let rank: SearchResultRank?
        func matches(_ other: Entry) -> Bool {
            entry.commandID == other.commandID && entry.name == other.name && entry.aliases == other.aliases &&
            entry.rankingKind == other.rankingKind && entry.matchScore == other.matchScore
        }
    }
    private struct RankingState {
        var ranked: [String: Ranked] = [:]
        var input: Input?
        var date = Date.distantPast
        var preparedNames: [String: SearchRanker.Name] = [:]
        var diagnostics = Diagnostics()

        mutating func rank(_ candidates: [Entry], owners: [CommandID: ModuleID], for input: Input, now: Date, cancellable: Bool = false) -> [Entry] {
            diagnostics = Diagnostics()
            if self.input != input || now.timeIntervalSince(date) >= 60 {
                ranked.removeAll()
                self.input = input
                date = now
            }
            let rank = LauncherSearchRanking(query: input.query, aliases: input.aliases,
                                             favorites: input.favorites, usage: input.usage, sensitivity: input.sensitivity,
                                             history: input.history, now: now)
            // Keep the names from the last nonempty query, including catalogs larger than NSCache.
            var currentNames: [String: SearchRanker.Name] = [:]
            func prepare(_ name: String) -> SearchRanker.Name {
                if let prepared = currentNames[name] { return prepared }
                let prepared: SearchRanker.Name
                if let cached = preparedNames[name] { prepared = cached }
                else { diagnostics.prepared += 1; prepared = SearchRanker.prepareName(name) }
                currentNames[name] = prepared
                return prepared
            }
            var nextRanked: [String: Ranked] = [:]
            var matches: [(Entry, SearchResultRank)] = []
            for entry in candidates {
                if cancellable && Task.isCancelled { return [] }
                let score: SearchResultRank?
                if let previous = ranked[entry.id], previous.matches(entry) {
                    diagnostics.reused += 1
                    // Reused ranks still own prepared names needed by the next
                    // query. A one-module refresh must not evict the other modules.
                    if !input.query.isEmpty {
                        for name in [entry.name] + entry.aliases + [input.aliases[entry.id] ?? ""] {
                            if let prepared = preparedNames[name] { currentNames[name] = prepared }
                        }
                    }
                    score = previous.rank
                } else {
                    diagnostics.scored += 1
                    if let explicit = entry.matchScore {
                        score = rank.explicitResult(id: entry.id, title: entry.name, score: explicit)
                    } else {
                        score = rank.match(id: entry.id, title: entry.name, names: entry.aliases,
                                           kind: entry.rankingKind, prepareName: prepare)
                    }
                }
                nextRanked[entry.id] = Ranked(entry: entry, owner: owners[entry.commandID], rank: score)
                if let score { matches.append((entry, score)) }
            }
            matches.sort { $0.1.precedes($1.1) }
            let results = matches.map(\.0)
            ranked = nextRanked

            // On the home screen, the user's order applies to the favorite slots.
            var ordered = results
            if input.query.isEmpty {
                let positions = results.indices.filter { input.favorites.contains(results[$0].id) }
                let byID = Dictionary(results.filter { input.favorites.contains($0.id) }.map { ($0.id, $0) },
                                      uniquingKeysWith: { first, _ in first })
                let favorites = input.favoriteOrder.compactMap { byID[$0] }
                if positions.count == favorites.count {
                    for (position, favorite) in zip(positions, favorites) { ordered[position] = favorite }
                }
            }

            if !currentNames.isEmpty { preparedNames = currentNames }
            return ordered
        }
    }

    private var state = RankingState()
    private var registryIdentity: ObjectIdentifier?
    private var generation: UInt64 = 0
    private var pending: Input?
    private var worker: Task<Void, Never>?
    // Presentation only. Execution and keyboard selection always use the current query.
    private var suggestionRows: [(entry: Entry, owner: ModuleID?)] = []
    // Only the active rows returned by compose are executable. A preview can span
    // two edits: keep its file highlight independent of its command highlight.
    struct RootSearchSession {
        var query = ""
        var rows: [Entry] = []
        var fileQuery = ""
        var retainedCount = 0

        mutating func publish(_ current: [Entry], query: String, filesPending: Bool) {
            let hasFiles = current.contains { $0.rankingKind == .file }
            let previousFiles = filesPending && !hasFiles ? rows.filter { $0.rankingKind == .file } : []
            self.query = query
            if previousFiles.isEmpty { fileQuery = query }
            rows = current + previousFiles
            retainedCount = previousFiles.count
        }
    }
    private(set) var lastDisplayedMatch: RootSearchSession?
    private var fileSnapshot: (input: Input, rows: [Entry])?
    func invalidateFiles() { fileSnapshot = nil }

    func clearDisplayedMatch() {
        lastDisplayedMatch = nil
        invalidateFiles()
    }

    var suggestions: [Entry] { suggestionRows.map(\.entry) }
    func discardSuggestions() {
        clearDisplayedMatch()
        suggestionRows.removeAll()
        if cached?.input.query.isEmpty == true { cached = nil }
    }
    var isPending: Bool { pending != nil }

    func cancelPending() {
        generation &+= 1
        worker?.cancel()
        worker = nil
        pending = nil
    }

    func invalidate(module: ModuleID? = nil) {
        invalidateFiles()
        cancelPending()
        if let module { suggestionRows.removeAll { $0.owner == module || $0.owner == nil } }
        else { suggestionRows.removeAll(); clearDisplayedMatch() }
        cached = nil
        if let module { state.ranked = state.ranked.filter { $0.value.owner != module } }
        else { state.ranked.removeAll(); state.input = nil }
    }

    func releasePreparedNames() {
        invalidate()
        state.preparedNames.removeAll()
    }

    private func cachedRows(_ input: Input, _ registry: LauncherModuleRegistry) -> [Entry]? {
        if registryIdentity != ObjectIdentifier(registry) {
            invalidate()
            registryIdentity = ObjectIdentifier(registry)
        }
        if let cached, cached.input == input, Date.now.timeIntervalSince(cached.date) < 60 {
            return cached.results
        }
        return nil
    }

    /// Providers consult live AppKit and module state. Only immutable rows and ranking state leave the UI thread.
    private func snapshot(_ input: Input, _ registry: LauncherModuleRegistry) -> ([Entry], [CommandID: ModuleID]) {
        var rows: [Entry] = []
        var owners: [CommandID: ModuleID] = [:]
        registry.enumerateCandidates(for: input, source: input.page == .root && input.namespace == nil ? .commands : nil) { entry, owner in
            rows.append(entry)
            owners[entry.commandID] = owner
        }
        return (rows, owners)
    }

    func results(for request: Input, registry: LauncherModuleRegistry) -> [Entry] {
        let input = request.commandKey
        return compose(commands: rankedCommands(input, registry), request: request, registry: registry)
    }

    private func rankedCommands(_ input: Input, _ registry: LauncherModuleRegistry) -> [Entry] {
        let start = ProcessInfo.processInfo.systemUptime
        defer { diagnostics.duration = ProcessInfo.processInfo.systemUptime - start }
        if let rows = cachedRows(input, registry) {
            diagnostics = Diagnostics()
            diagnostics.cacheHit = true
            return rows
        }
        if pending == input { cancelPending() }
        let (rows, owners) = snapshot(input, registry)
        let now = Date.now
        let ranked = state.rank(rows, owners: owners, for: input, now: now)
        diagnostics = state.diagnostics
        return finish(ranked, input, now)
    }

    func displayResults(for request: Input, registry: LauncherModuleRegistry,
                        snapshotMeasured: ((TimeInterval) -> Void)? = nil,
                        updated: @escaping () -> Void) -> [Entry] {
        let input = request.commandKey
        let commands = displayCommands(input, registry: registry, snapshotMeasured: snapshotMeasured, updated: updated)
        let rows = compose(commands: commands, request: request, registry: registry)
        if input.page == .root, input.namespace == nil, !input.query.isEmpty,
           !rows.isEmpty || (commands != nil && request.allowsFallback) {
            if lastDisplayedMatch == nil { lastDisplayedMatch = RootSearchSession() }
            lastDisplayedMatch?.publish(rows, query: input.query, filesPending: !request.allowsFallback)
        }
        return rows
    }

    private func displayCommands(_ input: Input, registry: LauncherModuleRegistry,
                                 snapshotMeasured: ((TimeInterval) -> Void)?,
                                 updated: @escaping () -> Void) -> [Entry]? {
        if pending != nil, pending != input { cancelPending() }
        if input.query.isEmpty { clearDisplayedMatch() }
        if let rows = cachedRows(input, registry) { return rows }
        guard pending == nil else { return nil }
        pending = input
        let token = generation
        DispatchQueue.main.async { [weak self, weak registry] in
            guard let self, let registry, self.generation == token else { return }
            let start = snapshotMeasured.map { _ in ProcessInfo.processInfo.systemUptime }
            let (rows, owners) = self.snapshot(input, registry)
            if let start { snapshotMeasured?(ProcessInfo.processInfo.systemUptime - start) }
            guard self.generation == token else { return }
            let previous = self.state
            let now = Date.now
            self.worker = Task.detached(priority: .userInitiated) { [weak self, weak registry] in
                guard !Task.isCancelled else { return }
                var next = previous
                let ranked = next.rank(rows, owners: owners, for: input, now: now, cancellable: true)
                guard !Task.isCancelled else { return }
                let finished = next
                await MainActor.run { [weak self, weak registry] in
                    guard let self, let registry, self.generation == token else { return }
                    self.state = finished
                    _ = self.finish(ranked, input, now)
                    self.pending = nil
                    self.worker = nil
                    updated()
                }
            }
        }
        return nil
    }

    private func compose(commands: [Entry]?, request input: Input, registry: LauncherModuleRegistry) -> [Entry] {
        let rows = commands ?? []
        guard input.page == .root, input.namespace == nil,
              !input.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return rows }
        let key = input.commandKey
        if fileSnapshot?.input != key {
            var files: [Entry] = []
            registry.enumerateCandidates(for: key, source: .files) { entry, _ in files.append(entry) }
            var lane = RankingState()
            fileSnapshot = (key, files.isEmpty ? [] : lane.rank(files, owners: [:], for: key, now: .now))
        }
        let files = fileSnapshot?.rows ?? []
        if !files.isEmpty {
            // Direct path actions carry an explicit score and precede ordinary commands.
            return files.first?.matchScore != nil ? files + rows : rows + files
        }
        if commands != nil, rows.isEmpty, input.allowsFallback, input.fallbackOrder.custom?.isEmpty != true {
            let catalog = registry.fallbackCatalog()
            let byID = Dictionary(catalog.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return input.fallbackOrder.ids(in: catalog).compactMap { id in
                guard var entry = byID[id] else { return nil }
                entry.fallbackQuery = input.query
                return entry
            }
        }
        return rows
    }

    private func finish(_ grouped: [Entry], _ input: Input, _ now: Date) -> [Entry] {
        if input.page == .root && input.namespace == nil && input.query.isEmpty {
            suggestionRows = grouped.lazy.filter { $0.rankingKind != .file && !$0.isFallback }
                .prefix(5).map { ($0, state.ranked[$0.id]?.owner) }
        }
        cached = (input, now, grouped)
        return grouped
    }
}

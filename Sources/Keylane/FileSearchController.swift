import OSLog
import AppKit
import Combine
import CoreServices
import Darwin
import KeylaneCore

private final class FileScanCancellation: @unchecked Sendable {
    private let lock = NSLock(); private var stopped = false
    func cancel() { lock.lock(); stopped = true; lock.unlock() }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
}
struct AutomaticFileExclusion: Codable, Identifiable, Equatable {
    var id: String { path }; let path: String; let reason: String; var events: Int
}
// Pending event paths cross queues; reconciliation state belongs only to writer.
private final class FileScanSession: @unchecked Sendable {
    let token: FileScanCancellation
    let epoch: String
    let options: FileSearchOptions
    private let lock = NSLock()
    private var pending = Set<String>()
    private var recursive = Set<String>()
    var updated = Set<String>()
    var removed = Set<String>()
    let usesTransientSeen: Bool
    let revalidatesBodies: Bool
    var transientSeenFinished = false // Writer queue only.
    let protectsVolumeRecovery: Bool
    var nativePatchSealed = false // Writer queue only.
    var nativeVolumeScans: [String: FileSearchIndex.VolumeRecoveryScan] = [:] // Writer queue only.
    init(token: FileScanCancellation, options: FileSearchOptions, usesTransientSeen: Bool,
         protectsVolumeRecovery: Bool, revalidatesBodies: Bool) {
        self.revalidatesBodies = revalidatesBodies
        self.protectsVolumeRecovery = protectsVolumeRecovery
        self.usesTransientSeen = usesTransientSeen
        self.token = token; self.options = options
        epoch = (options.contentSearch ? "c:" : "n:") + UUID().uuidString
    }
    func enqueue(_ paths: Set<String>, recursive descendants: Set<String>) {
        lock.lock(); defer { lock.unlock() }
        guard pending.count + paths.count <= 8192 else { return } // full dirty set still replays after baseline
        pending.formUnion(paths); recursive.formUnion(descendants.intersection(paths))
    }
    func takePaths() -> (paths: Set<String>, recursive: Set<String>) {
        lock.lock(); defer { lock.unlock() }
        let result = (pending, recursive)
        pending.removeAll(keepingCapacity: false); recursive.removeAll(keepingCapacity: false)
        return result
    }
    func isRemoved(_ path: String) -> Bool {
        guard !removed.isEmpty else { return false }
        if removed.contains(path) { return true }
        var end = path.endIndex
        while let slash = path[..<end].lastIndex(of: "/"), slash != path.startIndex {
            if removed.contains(String(path[..<slash])) { return true }
            end = slash
        }
        return removed.contains("/")
    }
    func supersedes(_ path: String) -> Bool { updated.contains(path) || isRemoved(path) }
}

final class FileSearchController: ObservableObject {
    private var aiIndexRevision = UUID()
    var aiAccessRevision: UUID { aiIndexRevision }
    @Published var options: FileSearchOptions { willSet { if newValue != options { aiIndexRevision = UUID() } } didSet { if options != oldValue { configure(old: oldValue) } } }
    @Published private(set) var automaticExclusions: [AutomaticFileExclusion] = [] { willSet { if newValue != automaticExclusions { aiIndexRevision = UUID() } } didSet { if Set(oldValue.map(\.path)) != Set(automaticExclusions.map(\.path)) { cancelContent() } } }
    @Published private(set) var stats = FileIndexStats()
    @Published private(set) var indexStatus = "尚未建立本地补充索引"
    @Published private(set) var inaccessible: [String] = []
    @Published private(set) var indexing = false
    @Published private(set) var contentIndexing = false
    @Published private(set) var indexPaused: Bool
    @Published private(set) var directorySort: FileDirectorySort
    @Published private(set) var browsingDirectory: URL?
    @Published private(set) var isSearching = false
    var updated: (([SpotlightFile], String) -> Void)?
    private let preferences: UserDefaults
    private let availableCapacity: (URL) -> Int64
    private let watchEnabled: Bool
    private let writer = DispatchQueue(label: "org.keylane.files.index", qos: .utility)
    private let scanQueue = DispatchQueue(label: "org.keylane.files.metadata", qos: .utility)
    private let patchQueue = DispatchQueue(label: "org.keylane.files.live-metadata", qos: .utility)
    private lazy var scanWork = LatestWorkQueue(queue: scanQueue)
    private lazy var patchWork = LatestWorkQueue(queue: patchQueue)
    private var scanSession: FileScanSession?
    private let contentQueue = DispatchQueue(label: "org.keylane.files.content", qos: .utility)
    private var contentLifetime = FileScanCancellation()
    private var contentBusy = false
    // Confined to the serial writer. Only the bounded batch currently being
    // extracted can carry recovery evidence to its eventual result commit.
    private final class ContentBatch {
        let token: FileScanCancellation
        let jobs: [FileSearchIndex.ContentJob]
        var permissionRecovery: [String: FileScanCancellation] = [:]

        init(token: FileScanCancellation, jobs: [FileSearchIndex.ContentJob]) {
            self.token = token
            self.jobs = jobs
        }
    }
    private var activeContentBatch: ContentBatch?

    private var contentFailure: String?
    private var contentRetryAfter = Date.distantPast
    private var pendingContentDrain: DispatchWorkItem?
    private var pendingContentRefresh: DispatchWorkItem?
    private let contentExtractor: ((FileSearchIndex.ContentJob, @escaping () -> Bool) throws -> String)?
    private let reader = DispatchQueue(label: "org.keylane.files.search", qos: .userInitiated)
    private let databaseURL: URL
    private var runtime: FileScanCancellation?
    var isRunning: Bool { runtime != nil }
    private var writeDB: FileSearchIndex?
    private var readDB: FileSearchIndex?
    private var cancellation = FileScanCancellation()
    private var queryVersion = 0
    private var pendingQuery: DispatchWorkItem?
    private var queryCancellation = FileScanCancellation()
    private var lastPublished: [SpotlightFile] = []
    private(set) var lastPublishedQuery = ""
    private var lastPublishedStatus = ""
    private var currentQuery = ""
    private var queryIsBlank: Bool { currentQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var includesQueryContents = true
    private var standalone = true
    private var showPathItself = false
    private var queryResultsVisible = true
    private var indexRefreshDeferred = false
    private var hasQuery = false
    private var recentPaths: [String]
    private var recentOpenDates: [String: Date]
    private let recentSpotlightSearch: (([String], @escaping ([RecentlyUsedFile]) -> Void) -> Void)?
    private var recentlyRemoved = Set<String>()
    private var preparedRecents: (roots: [String], expires: ContinuousClock.Instant, files: [RecentlyUsedFile])?
    private var usePreparedRecents = false
    private var queryStartedAt = 0.0
    private var localQueryResolved = false
    private var didStart = false
    private var restoringIndex = false
    private var checkpointConfiguration: String?
    private var checkpointLegacyConfiguration: String?
    private var indexFailure: String?
    private var grants: [String: Data]
    private var selectedScopePaths: Set<String>
    private var activeURLs: [URL] = []
    private var spotlight = SpotlightSearch()
    private var spotlightResults: [RankedFile] = []
    private var localResults: [RankedFile] = []
    private let mergeQueue = DispatchQueue(label: "org.keylane.files.merge", qos: .userInitiated)
    private lazy var queryWork = LatestWorkQueue(queue: reader)
    private lazy var mergeWork = LatestWorkQueue(queue: mergeQueue)
    private var mergeVersion = 0
    private var watch: FSEventStreamRef?
    private let eventQueue = DispatchQueue(label: "org.keylane.files.events", qos: .utility)
    private var watchLifetime: FileScanCancellation?
    private var acceptedEventID: FSEventStreamEventId = 0
    private var checkpointReady = false
    private var liveBaselineReady = false
    private var reconcilingUnprovedStartup = false
    private var waitingForVolumeRepairs = false
    private var pendingRepairPaths = Set<String>()
    private var replayingEvents = false
    private var pendingEvents: [IndexEventBatch] = []
    private var pendingEventCount = 0
    private var eventInbox = FileScanCancellation()
    private var localBacklogPending = false
    private var processingEvents = false
    private var wrapUpperBound: FSEventStreamEventId?
    private static let maxQueuedEvents = 8192
    private var pendingRefresh: DispatchWorkItem?
    private var pendingRefreshDeferred = false
    private var urgentRefresh = false
    private var nextIdleCheckpointUptime: TimeInterval = 0
    private let userLibraryPath = FileManager.default.homeDirectoryForCurrentUser.path + "/Library"
    private var restored: Set<String> = [] { didSet { if oldValue != restored { aiIndexRevision = UUID(); cancelContent() } } }
    private var dirtyPaths = Set<String>()
    private var dirtyRecursivePaths = Set<String>()
    static var defaults: FileSearchOptions {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return .recommendedScopes(home: home)
    }
    init(directory: URL? = nil, preferences: UserDefaults = .standard, defaultOptions: FileSearchOptions? = nil, watchChanges: Bool = true,
         availableCapacity: ((URL) -> Int64)? = nil, startImmediately: Bool = true,
         recentSpotlightSearch: (([String], @escaping ([RecentlyUsedFile]) -> Void) -> Void)? = nil,
         contentExtractor: ((FileSearchIndex.ContentJob, @escaping () -> Bool) throws -> String)? = nil) {
        self.preferences = preferences; self.watchEnabled = watchChanges
        self.contentExtractor = contentExtractor
        self.recentSpotlightSearch = recentSpotlightSearch
        indexPaused = preferences.bool(forKey: "fileIndexPaused")
        directorySort = preferences.string(forKey: "fileDirectorySort").flatMap(FileDirectorySort.init(rawValue:)) ?? .name
        recentPaths = Array((preferences.stringArray(forKey: "fileSearchRecentPaths") ?? []).prefix(60))
        let paths = Set(recentPaths)
        recentOpenDates = (preferences.dictionary(forKey: "fileSearchRecentOpenDates") as? [String: Date] ?? [:])
            .filter { paths.contains($0.key) }
        databaseURL = directory?.appendingPathComponent("index.sqlite") ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Keylane/FileSearch/index.sqlite")
        self.availableCapacity = availableCapacity ?? { url in (try? FileManager.default.attributesOfFileSystem(forPath:url.path)[.systemFreeSize] as? Int64) ?? 0 }
        options = preferences.data(forKey: "fileSearchOptions").flatMap { try? JSONDecoder().decode(FileSearchOptions.self, from: $0) } ?? defaultOptions ?? Self.defaults
        grants = preferences.dictionary(forKey: "fileSearchGrants") as? [String: Data] ?? [:]
        selectedScopePaths = Set(preferences.stringArray(forKey: "fileSearchSelectedScopes") ?? [])
        if preferences.data(forKey:"fileSearchOptions") == nil, preferences.string(forKey:"fileSearchScope") == "folder", let data = preferences.data(forKey:"fileSearchBookmark") {
            var stale = false
            if let url = try? URL(resolvingBookmarkData:data,options:[.withSecurityScope,.withoutUI],bookmarkDataIsStale:&stale) {
                options.roots = [url.path]; grants[url.path] = data
                preferences.set(grants,forKey:"fileSearchGrants")
                preferences.set(try? JSONEncoder().encode(options),forKey:"fileSearchOptions")
            }
        }
        restored = Set(preferences.stringArray(forKey: "fileSearchRestoredPaths") ?? [])
        automaticExclusions = preferences.data(forKey: "fileSearchAutomaticExclusions").flatMap { try? JSONDecoder().decode([AutomaticFileExclusion].self, from: $0) } ?? []
        // Move Python bytecode caches to an editable rule once. A later explicit
        // removal must survive restart, and unrelated custom rules are retained.
        if !preferences.bool(forKey: "fileSearchPythonCacheIgnoreMigrated") {
            if !options.ignorePatterns.contains("__pycache__") { options.ignorePatterns.append("__pycache__") }
            preferences.set(try? JSONEncoder().encode(options), forKey: "fileSearchOptions")
            preferences.set(true, forKey: "fileSearchPythonCacheIgnoreMigrated")
        }
        let previousExclusions = automaticExclusions
        automaticExclusions.removeAll { URL(fileURLWithPath: $0.path).lastPathComponent == "__pycache__" }
        if automaticExclusions != previousExclusions {
            preferences.set(try? JSONEncoder().encode(automaticExclusions), forKey: "fileSearchAutomaticExclusions")
        }
        if let data = preferences.data(forKey: "fileSearchLastStats"), let value = try? JSONDecoder().decode(FileIndexStats.self, from:data) { stats = value }
        spotlight.updated = { [weak self] results, _ in
            guard let self, self.isRunning else { return }
            self.spotlightResults = results
            if self.isSearching && !self.localQueryResolved && results.isEmpty { return }
            self.publish()
        }
        if indexPaused { indexStatus = "本地索引已暂停，仍可搜索已有条目。" }
        if startImmediately { startRuntime() }
    }

    func startRuntime() {
        guard runtime == nil else { return }
        let token = FileScanCancellation()
        runtime = token
        restoringIndex = true
        resolveGrants()
        let historyDomain = durableHistoryDomain
        reconcilingUnprovedStartup = historyDomain == nil && options.enabled && !indexPaused && watchEnabled && !authorizedRoots.isEmpty
        writer.async { [weak self] in
            guard let self, !token.cancelled else { return }
            do {
                self.writeDB = try FileSearchIndex(url: self.databaseURL)
                // The persisted row may belong to an older host stream. A
                // production host watcher has no proved restart history.
                if historyDomain == nil { try self.writeDB?.invalidateRecoveryPoint() }
                let recovery = historyDomain == nil ? nil : try self.writeDB?.recoveryPoint()
                try self.reader.sync {
                    guard !token.cancelled else { return }
                    self.readDB = try FileSearchIndex(url: self.databaseURL)
                    self.refreshStats(runtime: token)
                }
                DispatchQueue.main.async {
                    guard !token.cancelled else { return }
                    self.restoringIndex = false
                    self.restoreIndex(recovery, historyDomain: historyDomain)
                    self.drainContent()
                    if !self.queryIsBlank { self.reloadSearch() }
                }
            } catch {
                DispatchQueue.main.async {
                    if !token.cancelled { self.restoringIndex = false; self.reportIndexFailure(error) }
                }
            }
        }
    }

    private struct RecoveryConfiguration: Encodable {
        let version: Int
        var options: FileSearchOptions
        let restored: [String]
        let exclusions: [String]
        let rootIdentities: [String]

        func encoded() throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return String(decoding: try encoder.encode(self), as: UTF8.self)
        }
    }

    private static func indexOptions(_ options: FileSearchOptions) -> FileSearchOptions {
        var value = options
        value.searchFromLauncher = false  // Visibility, not index contents or authorization.
        return value
    }

    private static func recoveryConfiguration(options: FileSearchOptions, restored: Set<String>, exclusions: [String]) throws -> String {
        try recoveryConfigurationSnapshot(options: options, restored: restored, exclusions: exclusions).encoded()
    }

    private static func recoveryConfigurationSnapshot(options: FileSearchOptions, restored: Set<String>, exclusions: [String]) -> RecoveryConfiguration {
        let identities = options.roots.map { path -> String in
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return path + "\0unavailable" }
            return "\(path)\0\(attributes[.systemNumber] ?? "")\0\(attributes[.systemFileNumber] ?? "")"
        }
        return .init(version: 1, options: indexOptions(options), restored: restored.sorted(),
                     exclusions: exclusions.sorted(), rootIdentities: identities)
    }

    private static func nativeRecoveryConfiguration(options: FileSearchOptions, restored: Set<String>, exclusions: [String]) throws -> String {
        // Root membership and index rules still invalidate coverage. The
        // physical identity is stored separately in each native checkpoint;
        // a disconnected or replaced peer must not invalidate this root.
        try RecoveryConfiguration(version: 2, options: indexOptions(options), restored: restored.sorted(),
                                  exclusions: exclusions.sorted(), rootIdentities: []).encoded()
    }

    private var durableHistoryDomain: UUID? {
        #if KEYLANE_FILE_EVENT_TESTING
        // Synthetic cursor tests explicitly supply a domain for their quiet
        // stream; the real per-host watcher never supplies one.
        if testQuietIndexEventID != nil { return testDurableHistoryDomain }
        #endif
        return nil
    }

    private func restoreIndex(_ recovery: FileSearchIndex.RecoveryPoint?, historyDomain: UUID?) {
        guard !didStart, isRunning, options.enabled, !indexPaused, watchEnabled, !authorizedRoots.isEmpty else {
            if !didStart { reconcilingUnprovedStartup = false }
            return
        }
        // Keep ordinary service startup lazy when no history is proved.
        // The normal query path (or explicit reconciliation) launches a crawl.
        guard let historyDomain, historyDomain == durableHistoryDomain else { return }
        let config = eventConfiguration
        let token = cancellation
        restoringIndex = true
        #if KEYLANE_FILE_EVENT_TESTING
        testDidBeginIndexRestoration?()
        #endif
        eventQueue.async { [weak self] in
            var captured = Self.recoveryConfigurationSnapshot(options: config.options, restored: config.restored,
                                                               exclusions: config.exclusions.map(\.path))
            let fingerprint = try? captured.encoded()
            // Older v1 checkpoints stored the launcher bit. Accept that precise
            // alternate encoding using the same authorized roots and identities.
            var matches = fingerprint != nil && fingerprint == recovery?.configuration
            if !matches, fingerprint != nil, let recovery {
                captured.options.searchFromLauncher = true
                matches = (try? captured.encoded()) == recovery.configuration
            }
            let matchesRecovery = matches
            DispatchQueue.main.async {
                guard let self, self.cancellation === token else { return }
                self.restoringIndex = false
                guard !token.cancelled, !self.didStart, self.isRunning,
                      self.options.enabled, !self.indexPaused else { return }
                guard config == self.eventConfiguration else {
                    // Only a real index setting change needs a fresh comparison.
                    // Complete this attempt before retrying so search never wedges.
                    self.restoreIndex(recovery, historyDomain: historyDomain)
                    return
                }
                if let recovery, let fingerprint, self.durableHistoryDomain == historyDomain,
                   recovery.historyDomain == historyDomain, recovery.eventID > 0,
                   recovery.eventID <= self.currentIndexEventID(), matchesRecovery {
                    self.acceptedEventID = recovery.eventID
                    self.startWatch(since: recovery.eventID)
                    if self.watchLifetime != nil {
                        self.checkpointReady = true
                        self.liveBaselineReady = true
                        self.checkpointConfiguration = fingerprint
                        self.checkpointLegacyConfiguration = recovery.configuration == fingerprint ? nil : recovery.configuration
                        self.didStart = true
                        self.pendingRepairPaths = recovery.retryPaths
                        self.dirtyPaths.formUnion(recovery.retryPaths)
                        self.dirtyRecursivePaths.formUnion(recovery.retryPaths)
                        self.urgentRefresh = true
                        self.scheduleRefresh()
                        self.indexStatus = "正在恢复文件变化…"
                        self.drainContent()
                    } else { self.startIndex() }
                } else {
                    self.startIndex()
                }
            }
        }
    }

    func stopRuntime() {
        guard let runtime else { return }
        cancelContent()
        runtime.cancel()
        self.runtime = nil
        recentlyRemoved.removeAll()
        cancellation.cancel()
        scanWork.cancel(); patchWork.cancel(); scanSession = nil
        cancellation = FileScanCancellation()
        cancel()
        stopWatch()
        didStart = false
        restoringIndex = false
        checkpointConfiguration = nil
        checkpointLegacyConfiguration = nil
        checkpointReady = false
        reconcilingUnprovedStartup = false
        waitingForVolumeRepairs = false
        acceptedEventID = 0
        wrapUpperBound = nil
        pendingRepairPaths.removeAll()
        indexFailure = nil
        indexing = false
        inaccessible = []
        lastPublished = []
        lastPublishedQuery = ""
        lastPublishedStatus = ""
        indexStatus = "文件搜索扩展已关闭"
        updated?([], indexStatus)
        resolveGrants()
        writer.async { [weak self] in self?.writeDB = nil }
        reader.async { [weak self] in self?.readDB = nil }
    }

    deinit { contentLifetime.cancel(); pendingContentDrain?.cancel(); pendingContentRefresh?.cancel(); stopWatch(); cancelMerge(); cancellation.cancel(); activeURLs.forEach { $0.stopAccessingSecurityScopedResource() } }
    private func configure(old: FileSearchOptions) {
        preferences.set(try? JSONEncoder().encode(options), forKey: "fileSearchOptions")
        var previous = old; previous.searchFromLauncher = options.searchFromLauncher
        guard previous != options, let runtime else { return }
        let changedExclusions = Set(previous.excludedPaths).symmetricDifference(options.excludedPaths)
        previous.excludedPaths = options.excludedPaths
        if previous == options {
            cancelContent()
            reloadSearch()
            if !indexPaused {
                dirtyPaths.formUnion(changedExclusions)
                dirtyRecursivePaths.formUnion(changedExclusions)
                urgentRefresh = true
                scheduleRefresh()
            }
            return
        }
        cancelContent(); stopSearchJobs(); cancellation.cancel(); stopWatch()
        scanWork.cancel(); patchWork.cancel(); scanSession = nil
        let contentEnabled = options.contentSearch
        let removed = old.roots.filter { !options.roots.contains($0) }
        writer.async { [weak self] in
            guard let self else { return }
            do { for root in removed { try self.writeDB?.removeScope(root) }; if !contentEnabled { try self.writeDB?.clearBodies() } } catch {
                DispatchQueue.main.async { if !runtime.cancelled { self.indexStatus = error.localizedDescription } }
            }
        }
        if options.enabled {
            startIndex()
            reloadSearch()
        }
        else { restoringIndex = false; indexing = false; isSearching = false; indexStatus = "文件搜索已关闭"; updated?([], indexStatus) }
    }
    private func resolveGrants() {
        cancelContent()
        aiIndexRevision = UUID()
        activeContentGrants.removeAll()
        activeURLs.forEach { $0.stopAccessingSecurityScopedResource() }; activeURLs = []
        guard isRunning else { return }
        for (path,data) in grants {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope,.withoutUI], bookmarkDataIsStale: &stale), url.startAccessingSecurityScopedResource() {
                activeURLs.append(url)
                if !stale, url.standardizedFileURL.path == path { activeContentGrants.insert(path) }
            }
        }
    }
    var hasAuthorizedScope: Bool {
        authorizedRoots.contains { path in
            var directory: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &directory)
                && directory.boolValue && FileManager.default.isReadableFile(atPath: path)
        }
    }

    private var authorizedRoots: [String] {
        // Authorization survives a disconnected volume. The scanner applies
        // keepRemovedVolumes when a configured root is temporarily missing.
        options.roots.filter { selectedScopePaths.contains($0) || grants[$0] != nil }
    }

    private var activeContentGrants: Set<String> = []
    private var contentAuthorizedRoots: Set<String> {
        Set(authorizedRoots.filter { grants[$0] == nil ? selectedScopePaths.contains($0) : activeContentGrants.contains($0) })
    }

    private var authorizedOptions: FileSearchOptions {
        var authorized = options
        authorized.roots = authorizedRoots
        return authorized
    }

    func inspect(_ url: URL) throws -> SpotlightFile {
        guard isRunning, options.enabled else { throw FileSearchLocation.Failure.outsideScope }
        var locations = FileSearchLocation(options: authorizedOptions, automaticExclusions: automaticExclusions.map(\.path), restored: restored)
        return try locations.item(at: url)
    }

    func prepareFileDrag(_ url: URL) throws -> ResultFileDragPayload {
        _ = try inspect(url)
        return try ResultFileDragPayload(urls: [url], scopes: activeURLs)
    }

    func rememberOpenedFile(_ file: SpotlightFile) {
        guard !file.isDirectory else { return }
        recentPaths.removeAll { $0 == file.id }
        recentPaths.insert(file.id, at: 0)
        if recentPaths.count > 60 { recentPaths.removeLast() }
        recentOpenDates[file.id] = Date()
        saveRecentHistory()
    }

    private func saveRecentHistory() {
        let retained = Set(recentPaths)
        recentOpenDates = recentOpenDates.filter { retained.contains($0.key) }
        preferences.set(recentPaths, forKey: "fileSearchRecentPaths")
        preferences.set(recentOpenDates, forKey: "fileSearchRecentOpenDates")
    }

    func setDirectorySort(_ sort: FileDirectorySort) {
        guard directorySort != sort else { return }
        directorySort = sort
        preferences.set(sort.rawValue, forKey: "fileDirectorySort")
        if browsingDirectory != nil { reloadSearch() }
    }

    func setIndexPaused(_ paused: Bool) {
        guard indexPaused != paused else { return }
        indexPaused = paused
        preferences.set(paused, forKey: "fileIndexPaused")
        if paused {
            cancelContent()
            cancellation.cancel()
            scanWork.cancel(); patchWork.cancel(); scanSession = nil
            cancellation = FileScanCancellation()
            restoringIndex = false
            stopWatch()
            indexing = false
            indexStatus = "本地索引已暂停，仍可搜索已有条目。"
        } else { startIndex() }
        if localQueryResolved { publish() }
    }

    func exclude(_ url: URL) throws -> String {
        let item = try inspect(url)
        guard !authorizedRoots.contains(item.id) else {
            throw FileSearchLocation.Failure.scopeRoot
        }
        if !options.excludedPaths.contains(item.id) {
            let path = item.id
            let visible = lastPublished.filter { !FileSearchLocation.contains($0.id, in: path) }
            options.excludedPaths.append(path)
            if hasQuery { emit(visible, visible.isEmpty ? "没有匹配项。" : lastPublishedStatus) }
        }
        return item.id
    }

    func undoExclusion(_ path: String) {
        options.excludedPaths.removeAll { $0 == path }
    }

    func mutationTarget(_ url: URL) throws -> FileResultOperations.Target {
        let file = try inspect(url)
        guard !authorizedRoots.contains(file.id),
              let root = authorizedRoots.filter({ FileSearchLocation.contains(file.id, in: $0) }).max(by: { $0.count < $1.count }),
              let canonicalRoot = FileSearchLocation.canonicalPath(root) else { throw FileResultOperations.Failure.unsupported }
        let relative = file.id.dropFirst(root.count).drop(while: { $0 == "/" })
        let expected = URL(fileURLWithPath: canonicalRoot).appendingPathComponent(String(relative)).path
        guard FileSearchLocation.canonicalPath(file.id) == expected else { throw FileResultOperations.Failure.unsupported }
        return try FileResultOperations.target(for: file.url)
    }

    func refreshAfterFileAction(_ url: URL, removed: Bool) {
        guard isRunning, options.enabled else { return }
        if removed {
            // A pre-mutation merge must not restore a row hidden immediately below.
            cancelMerge()
            recentlyRemoved.insert(url.path)
            let visible = lastPublished.filter { !FileSearchLocation.contains($0.id, in: url.path) }
            emit(visible, visible.isEmpty ? "没有匹配项。" : lastPublishedStatus)
            recentPaths.removeAll { FileSearchLocation.contains($0, in: url.path) }
            saveRecentHistory()
            let roots = authorizedRoots
            let token = runtime
            let activeScan = scanSession
            writer.async { [weak self] in
                guard let self, token?.cancelled == false else { return }
                do {
                    let epoch = UUID().uuidString
                    for root in roots { try self.writeDB?.removeUnseen(root: root, subtree: url.path, epoch: epoch) }
                    if let activeScan, !activeScan.token.cancelled {
                        activeScan.updated.remove(url.path); activeScan.removed.insert(url.path)
                    }
                } catch {
                    DispatchQueue.main.async { if token?.cancelled == false { self.indexStatus = error.localizedDescription } }
                }
                DispatchQueue.main.async {
                    guard token?.cancelled == false else { return }
                    self.recentlyRemoved.remove(url.path)
                    self.reloadSearch()
                }
            }
        }
        if !indexPaused {
            dirtyPaths.insert(url.path)
            dirtyRecursivePaths.insert(url.path)
            scheduleRefresh()
        }
        if !removed && (browsingDirectory != nil || queryIsBlank) { reloadSearch() }
    }

    func applyPermissionEnabled(_ enabled: Bool) {
        var updated = options
        updated.enabled = enabled && hasAuthorizedScope
        if updated != options { options = updated }
    }

    func addScope(suggested: URL? = nil) {
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = true
        panel.directoryURL = suggested ?? FileManager.default.homeDirectoryForCurrentUser
        panel.message = "选择并授权文件搜索范围。中文文件名不需要额外语言设置；内容搜索另行开启。"
        panel.prompt = "添加搜索范围"
        guard panel.runModal() == .OK else { return }
        var roots = options.roots
        for url in panel.urls {
            let path = url.standardizedFileURL.path
            selectedScopePaths.insert(path)
            if let data = try? url.bookmarkData(options: [.withSecurityScope,.securityScopeAllowOnlyReadAccess], includingResourceValuesForKeys: nil, relativeTo: nil) { grants[path] = data }
            if !roots.contains(path) { roots.append(path) }
        }
        preferences.set(grants, forKey: "fileSearchGrants")
        preferences.set(Array(selectedScopePaths), forKey: "fileSearchSelectedScopes")
        resolveGrants()
        if options.roots == roots { startIndex() } else { options.roots = roots }
    }
    func removeScope(_ path: String) {
        grants.removeValue(forKey: path)
        selectedScopePaths.remove(path)
        preferences.set(grants, forKey: "fileSearchGrants")
        preferences.set(Array(selectedScopePaths), forKey: "fileSearchSelectedScopes")
        options.roots.removeAll { $0 == path }
        resolveGrants()
    }
    func restore(_ path: String) {
        restored.insert(path)
        preferences.set(restored.sorted(), forKey: "fileSearchRestoredPaths")
        automaticExclusions.removeAll { $0.path == path }
        saveAutomatic()
        startIndex()
    }
    private func saveAutomatic() { preferences.set(try? JSONEncoder().encode(automaticExclusions), forKey: "fileSearchAutomaticExclusions") }
    func reset() {
        grants.removeAll()
        selectedScopePaths.removeAll()
        preferences.removeObject(forKey: "fileSearchGrants")
        preferences.removeObject(forKey: "fileSearchSelectedScopes")
        resolveGrants()
        automaticExclusions = []
        restored.removeAll()
        churn.removeAll()
        preferences.removeObject(forKey: "fileSearchRestoredPaths")
        saveAutomatic()
        recentPaths = []
        recentOpenDates = [:]
        preferences.removeObject(forKey: "fileSearchRecentPaths")
        preferences.removeObject(forKey: "fileSearchRecentOpenDates")
        indexPaused = false
        preferences.removeObject(forKey: "fileIndexPaused")
        directorySort = .name
        preferences.removeObject(forKey: "fileDirectorySort")
        options = Self.defaults
    }
    func cancel() {
        indexRefreshDeferred = false
        cancelMerge()
        let wasSearching = hasQuery
        hasQuery = false
        browsingDirectory = nil
        queryVersion += 1; queryWork.cancel(); pendingQuery?.cancel(); pendingQuery = nil; queryCancellation.cancel(); spotlight.cancel(); currentQuery = ""; localResults = []; spotlightResults = []; localQueryResolved = false; isSearching = false
        lastPublished = []
        lastPublishedQuery = ""
        lastPublishedStatus = ""
        if wasSearching {
            reader.async { [weak self] in self?.readDB?.releaseCachedPages() }
        }
    }
    func search(_ text: String, includeContents: Bool = true, standalone: Bool = true, showPathItself: Bool = false) {
        let scopeChanged = includesQueryContents != includeContents || self.standalone != standalone
        let changed = !hasQuery || currentQuery != text || scopeChanged || self.showPathItself != showPathItself
        if changed {
            indexRefreshDeferred = false
            // A → B → A must publish again even when the second A has identical rows.
            if !standalone { lastPublishedQuery = "" }
        }
        hasQuery = true
        currentQuery = text
        includesQueryContents = includeContents
        self.standalone = standalone
        self.showPathItself = showPathItself
        guard isRunning, options.enabled else { emit([], "文件搜索已关闭，请在设置中开启。"); return }
        if let path = FileSearchLocation.typedURL(text) {
            searchLocation(path, browse: standalone && !showPathItself)
            return
        }
        browsingDirectory = nil
        let blank = queryIsBlank
        if blank, standalone {
            searchRecentFiles()
            return
        }
        guard !blank, text.count <= 256 else {
            stopSearchJobs()
            isSearching = false
            emit([], text.count > 256 ? "文件搜索最多256个字符。" : "输入文件名或多个关键词；搜索范围可在设置中添加并授权。")
            return
        }
        if !didStart && !restoringIndex { startInitialIndex() }
        guard changed else { return }
        queryStartedAt = ProcessInfo.processInfo.systemUptime
        stopSearchJobs()
        isSearching = true
        if scopeChanged { emit([], "正在搜索…") }
        let roots = authorizedRoots
        if !options.useIgnoreFiles, !roots.isEmpty {
            spotlight.search(text, root: roots.count == 1 ? URL(fileURLWithPath: roots[0]) : nil)
        }
        refreshQuery(delay: 0.06)
    }

    private func stopSearchJobs() {
        cancelMerge()
        queryVersion += 1
        queryWork.cancel()
        pendingQuery?.cancel()
        queryCancellation.cancel()
        spotlight.cancel()
        localResults = []
        spotlightResults = []
        localQueryResolved = false
    }

    private func reloadSearch() {
        guard hasQuery else { return }
        let query = currentQuery
        hasQuery = false
        search(query, includeContents: includesQueryContents, standalone: standalone, showPathItself: showPathItself)
    }

    /// Capture authorization metadata only. Filesystem validation runs off the UI actor.
    @MainActor func aiReadScope() throws -> (@Sendable () -> FileSearchLocation) {
        guard isRunning, options.enabled else { throw AIToolContractError.unavailable }
        let options = authorizedOptions, exclusions = automaticExclusions.map(\.path), restored = restored
        return { FileSearchLocation(options: options, automaticExclusions: exclusions, restored: restored) }
    }

    /// Pure declaration snapshot. Search runs only after the file tool's root-bound approval.
    @MainActor func aiToolIndexSource() -> AIFileToolIndexSource? {
        guard let runtime, !runtime.cancelled, options.enabled else { return nil }
        let revision = aiIndexRevision, config = options, scopeGrants = grants, selected = selectedScopePaths
        let exclusions = automaticExclusions, restoredPaths = restored
        let current: @MainActor @Sendable () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.runtime === runtime && !runtime.cancelled && self.aiIndexRevision == revision &&
                self.options == config && self.grants == scopeGrants && self.selectedScopePaths == selected &&
                self.automaticExclusions == exclusions && self.restored == restoredPaths
        }
        return .init(isCurrent: current, search: { [weak self] query, directory in
            guard let self, current() else { throw CancellationError() }
            let result = try await self.aiSearch(query, limit: 200, within: directory)
            guard current() else { throw CancellationError() }
            return result.map(\.url.path)
        })
    }

    /// Independent bounded filename query. Never changes the visible page or starts an index scan.
    @MainActor func aiSearch(_ query: String, limit: Int, within: String? = nil) async throws -> [SpotlightFile] {
        guard let runtime, options.enabled, (1...200).contains(limit) else { throw AIToolContractError.unavailable }
        var snapshot = authorizedOptions
        snapshot.contentSearch = false
        let config = snapshot
        let exclusions = automaticExclusions.map(\.path)
        let restoredPaths = restored
        let cancellation = FileScanCancellation()
        return try await withTaskCancellationHandler {
            let result: [SpotlightFile] = try await withCheckedThrowingContinuation { continuation in
                reader.async(execute: DispatchWorkItem { [weak self] in
                    do {
                        guard let self, let db = self.readDB, !runtime.cancelled, !cancellation.cancelled else { throw CancellationError() }
                        var locations = FileSearchLocation(options: config, automaticExclusions: exclusions, restored: restoredPaths)
                        let files = try db.search(query, options: config, excluded: exclusions + config.excludedPaths, limit: limit, within: within,
                            pathAllowed: { locations.includesSavedResult(at: $0, directory: $1) },
                            isCancelled: { cancellation.cancelled || runtime.cancelled })
                        continuation.resume(returning: files)
                    } catch { continuation.resume(throwing: error) }
                })
            }
            try Task.checkCancellation()
            var latest = authorizedOptions
            latest.contentSearch = false
            guard !runtime.cancelled, options.enabled, latest == config,
                  automaticExclusions.map(\.path) == exclusions else { throw AIToolContractError.unavailable }
            return result
        } onCancel: { cancellation.cancel() }
    }

    func recentForLauncherSwipe() async -> [SpotlightFile] {
        guard options.enabled else { return [] }
        let config = authorizedOptions
        let paths = recentPaths
        let dates = recentOpenDates
        let exclusions = automaticExclusions.map(\.path)
        let restored = restored
        let removed = recentlyRemoved
        // The visible search cancels its own Spotlight query when entering a page.
        let previewSpotlight = SpotlightSearch()
        defer { withExtendedLifetime(previewSpotlight) {} }
        let search = recentSpotlightSearch ?? previewSpotlight.recentlyUsed
        let system: [RecentlyUsedFile] = await withCheckedContinuation { continuation in
            search(config.roots) { continuation.resume(returning: $0) }
        }
        guard !Task.isCancelled else { return [] }
        preparedRecents = (config.roots, ContinuousClock.now + .seconds(10), system)
        return await withCheckedContinuation { continuation in
            reader.async {
                let files = Self.recentFiles(paths: paths, dates: dates, system: system, config: config,
                                             exclusions: exclusions, restored: restored, removed: removed, limit: 12)
                continuation.resume(returning: files)
            }
        }
    }

    func usePreparedRecentsOnNextSearch() {
        usePreparedRecents = true
    }

    private nonisolated static func recentFiles(
        paths: [String], dates: [String: Date], system: [RecentlyUsedFile],
        config: FileSearchOptions, exclusions: [String], restored: Set<String>, removed: Set<String>,
        limit: Int, cancellation: FileScanCancellation? = nil
    ) -> [SpotlightFile] {
        var used = dates
        for file in system where file.date > (used[file.path] ?? .distantPast) {
            used[file.path] = file.date
        }
        let newest = used.keys.sorted { a, b in
            let first = used[a] ?? .distantPast
            let second = used[b] ?? .distantPast
            return first == second ? a < b : first > second
        }
        let candidates = newest + paths.filter { used[$0] == nil }
        var locations = FileSearchLocation(options: config, automaticExclusions: exclusions, restored: restored)
        var seen = Set<String>()
        var files: [SpotlightFile] = []
        for path in candidates {
            if cancellation?.cancelled == true { return [] }
            guard path.hasPrefix("/"), !removed.contains(where: { FileSearchLocation.contains(path, in: $0) }),
                  let file = try? locations.item(at: URL(fileURLWithPath: path)), !file.isDirectory,
                  let canonical = FileSearchLocation.canonicalPath(file.id),
                  seen.insert(canonical).inserted else { continue }
            files.append(file)
            if files.count == limit { break }
        }
        return files
    }

    private func searchRecentFiles() {
        stopSearchJobs()
        let cancellation = FileScanCancellation()
        queryCancellation = cancellation
        let ticket = queryVersion
        let config = authorizedOptions
        let paths = recentPaths
        let dates = recentOpenDates
        let exclusions = automaticExclusions.map(\.path)
        let restored = restored
        let removed = recentlyRemoved
        isSearching = true
        if lastPublishedQuery != currentQuery { emit([], "正在载入最近使用的文件…") }

        let publish: ([RecentlyUsedFile], Bool) -> Void = { [weak self] system, finished in
            guard let self, !cancellation.cancelled else { return }
            self.reader.async { [weak self] in
                guard !cancellation.cancelled else { return }
                let files = Self.recentFiles(paths: paths, dates: dates, system: system, config: config,
                                             exclusions: exclusions, restored: restored, removed: removed,
                                             limit: 30, cancellation: cancellation)
                DispatchQueue.main.async {
                    guard let self, self.queryVersion == ticket, self.isRunning, self.options.enabled, !cancellation.cancelled,
                          finished || !files.isEmpty else { return }
                    self.emit(files, files.isEmpty ? "最近打开的文件会显示在这里。" : "最近使用")
                    self.isSearching = !finished
                }
            }
        }
        let usePrepared = usePreparedRecents
        usePreparedRecents = false
        if usePrepared, let preparedRecents, preparedRecents.roots == config.roots,
           preparedRecents.expires > ContinuousClock.now {
            publish(preparedRecents.files, true)
            return
        }
        if !paths.isEmpty { publish([], false) }
        let search = recentSpotlightSearch ?? spotlight.recentlyUsed
        search(config.roots) { publish($0, true) }
    }

    private func searchLocation(_ url: URL, browse: Bool) {
        stopSearchJobs()
        let cancellation = FileScanCancellation()
        queryCancellation = cancellation
        let ticket = queryVersion
        let config = authorizedOptions
        let exclusions = automaticExclusions.map(\.path)
        let restored = restored
        let sort = directorySort
        if !browse { browsingDirectory = nil }
        isSearching = true
        queryWork.submit { [weak self] latest in
            guard !cancellation.cancelled, !latest.isCancelled else { return }
            var locations = FileSearchLocation(options: config, automaticExclusions: exclusions, restored: restored)
            let result = Result { () -> ([SpotlightFile], String, URL?) in
                let file = try locations.item(at: url)
                if browse && file.isDirectory {
                    let children = try locations.children(of: file.url, sortedBy: sort, isCancelled: { cancellation.cancelled || latest.isCancelled })
                    return (children, children.isEmpty ? "该文件夹没有可显示的项目。" : "\(file.name) · \(children.count) 项", file.url)
                }
                return ([file], file.url.path, nil)
            }
            DispatchQueue.main.async {
                guard let self, self.queryVersion == ticket, !cancellation.cancelled, !latest.isCancelled else { return }
                switch result {
                case .success(let (items, status, directory)):
                    self.browsingDirectory = directory
                    self.emit(items, status)
                case .failure(let error):
                    self.browsingDirectory = nil
                    self.emit([], error.localizedDescription)
                }
                self.isSearching = false
            }
        }
    }
    func setQueryResultsVisible(_ visible: Bool) {
        queryResultsVisible = visible
        if visible && indexRefreshDeferred {
            indexRefreshDeferred = false
            refreshIndexedResults()
        }
    }

    // Index maintenance continues while the launcher is covered. Only the
    // presentation query can wait until its results are visible again.
    private func refreshIndexedResults() {
        guard hasQuery, !queryIsBlank else { return }
        guard queryResultsVisible else {
            indexRefreshDeferred = true
            return
        }
        if FileSearchLocation.typedURL(currentQuery) == nil { refreshQuery() }
        else { reloadSearch() }
    }

    private func refreshQuery(delay: Double = 0) {
        guard isRunning, options.enabled, !queryIsBlank else { return }
        pendingQuery?.cancel()
        if queryCancellation.cancelled { queryCancellation = FileScanCancellation() }
        let cancellation = queryCancellation
        let ticket = queryVersion
        let text = currentQuery
        var config = authorizedOptions
        // Show permission/ignore-filtered names immediately; do not reveal a
        // match from cached body text while an unverified baseline is rebuilding.
        config.contentSearch = config.contentSearch && includesQueryContents && !reconcilingUnprovedStartup
        let queryOptions = config
        let showNamesFirst = standalone && isSearching && !localQueryResolved && config.contentSearch
            && FileSearchRules.tokens(text).allSatisfy { FileSearchRules.fold($0).count < 3 }
        let excluded = options.excludedPaths + automaticExclusions.map(\.path)
        let restoredPaths = restored
        let work = DispatchWorkItem { [weak self] in
            guard let self, !cancellation.cancelled else { return }
            self.queryWork.submit(cancelActive: false) { [weak self] latest in
                guard let self, !cancellation.cancelled, !latest.isCancelled else { return }
                #if KEYLANE_FILE_EVENT_TESTING
                self.testBeforeLocalQuery?(text)
                #endif
                guard !cancellation.cancelled, !latest.isCancelled else { return }
                do {
                    var locations = FileSearchLocation(options: queryOptions, automaticExclusions: excluded, restored: restoredPaths)
                    let databaseStart = ProcessInfo.processInfo.systemUptime
                    let preview: ([RankedFile]) -> Void = { names in
                        guard showNamesFirst else { return }
                        if !names.isEmpty {
                            DispatchQueue.main.async {
                                guard self.queryVersion == ticket, !cancellation.cancelled, !latest.isCancelled,
                                      !self.localQueryResolved else { return }
                                self.localResults = names
                                self.publish()
                            }
                        }
                        #if KEYLANE_FILE_EVENT_TESTING
                        self.testBeforeShortContentSearch?()
                        #endif
                    }
                    let words = FileSearchRules.tokens(text)
                    if showNamesFirst, !(words.count == 1 && FileSearchRules.fold(words[0]).count == 2) {
                        var namesOnly = queryOptions
                        namesOnly.contentSearch = false
                        preview(try self.readDB?.searchRanked(text, options: namesOnly, excluded: excluded,
                            pathAllowed: { locations.includesSavedResult(at: $0, directory: $1) },
                            isCancelled: { cancellation.cancelled || latest.isCancelled }) ?? [])
                    }
                    let result = try self.readDB?.searchRanked(text, options: queryOptions, excluded: excluded,
                        pathAllowed: { locations.includesSavedResult(at: $0, directory: $1) },
                        onNameMatches: preview,
                        isCancelled: { cancellation.cancelled || latest.isCancelled }) ?? []
                    let databaseMS = Int((ProcessInfo.processInfo.systemUptime - databaseStart) * 1000)
                    DispatchQueue.main.async {
                        guard self.queryVersion == ticket, !cancellation.cancelled, !latest.isCancelled else { return }
                        self.localResults = result
                        self.localQueryResolved = true
                        self.publish(databaseMS: databaseMS)
                    }
                } catch {
                    DispatchQueue.main.async {
                        guard self.queryVersion == ticket, !cancellation.cancelled, !latest.isCancelled else { return }
                        self.localQueryResolved = true
                        if !self.spotlightResults.isEmpty { self.publish() }
                        else {
                            self.emit([], error.localizedDescription)
                            self.isSearching = false
                        }
                    }
                }
            }
        }
        pendingQuery = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    private func emit(_ rows: [SpotlightFile], _ status: String) {
        guard lastPublished != rows || lastPublishedStatus != status || lastPublishedQuery != currentQuery else { return }
        lastPublished = rows; lastPublishedStatus = status; lastPublishedQuery = currentQuery; updated?(rows, status)
    }
    private func cancelMerge() {
        mergeWork.cancel()
        mergeVersion += 1
    }

    private func publish(databaseMS: Int? = nil) {
        guard isRunning, options.enabled, !queryIsBlank else { return }
        let ticket = mergeVersion
        let query = currentQuery
        let config = authorizedOptions
        let exclusions = config.excludedPaths + automaticExclusions.map(\.path)
        let resolved = localQueryResolved
        let local = localResults
        let removed = recentlyRemoved
        let system = config.useIgnoreFiles ? [] : spotlightResults
        let restored = restored
        mergeWork.submit(cancelActive: false) { [weak self] latest in
            var locations = FileSearchLocation(options: config, automaticExclusions: exclusions, restored: restored)
            func saved(_ hit: RankedFile) -> Bool {
                !removed.contains { FileSearchLocation.contains(hit.file.id, in: $0) }
                    && locations.includesSavedResult(at: hit.file.id, directory: hit.file.isDirectory)
            }
            guard let ordered = FileSearchMerge.top(local: local, system: system, acceptsLocal: saved,
                acceptsSystem: { hit in
                    config.roots.contains { FileSearchLocation.contains(hit.file.id, in: $0) }
                        && saved(hit) && (try? locations.item(at: hit.file.url)) != nil
                }, isCancelled: { latest.isCancelled }) else { return }
            var best: [SpotlightFile] = []
            for hit in ordered {
                guard !latest.isCancelled else { return }
                best.append(hit.file.readingResourceMetadata())
            }
            let truncated = ordered.count >= 200
            DispatchQueue.main.async {
                guard let self, !latest.isCancelled, self.mergeVersion == ticket, self.currentQuery == query else { return }
                guard resolved || !best.isEmpty else { return }
                var rows = best
                if self.lastPublishedQuery == query {
                    let byID = Dictionary(uniqueKeysWithValues: best.map { ($0.id, $0) })
                    let previousIDs = Set(self.lastPublished.map(\.id))
                    rows = self.lastPublished.compactMap { byID[$0.id] } + best.filter { !previousIDs.contains($0.id) }
                }
                let status: String
                if !rows.isEmpty {
                    let notice = self.indexPaused ? "本地索引已暂停" : (self.indexFailure ?? (self.includesQueryContents ? self.contentFailure : nil))
                    status = "\(rows.count)项\(truncated ? " · 请增加关键词" : "")"
                        + (notice.map { " · " + $0 } ?? "")
                } else if self.indexPaused {
                    status = "本地索引已暂停。恢复索引后可搜索新增或更新的文件。"
                } else if let failure = self.indexFailure {
                    status = failure
                } else if self.indexing {
                    status = "正在建立索引，完成后自动更新结果。"
                } else if let failure = self.contentFailure, self.includesQueryContents {
                    status = failure
                } else if self.contentIndexing && self.includesQueryContents {
                    status = "正在后台补充正文索引，完成后自动更新结果。"
                } else {
                    status = "请检查搜索范围、忽略规则或文件夹授权。"
                }
                let completed = self.isSearching && resolved
                if completed { self.isSearching = false }
                self.emit(rows, status)
                if completed {
                    if let databaseMS, self.standalone {
                        let elapsed = Int((ProcessInfo.processInfo.systemUptime - self.queryStartedAt) * 1000)
                        Logger(subsystem: "org.keylane.launcher", category: "file-search-timing")
                            .debug("completed total_ms=\(elapsed) database_ms=\(databaseMS) rows=\(rows.count)")
                    }
                }
            }
        }
    }
    private func refreshStats(runtime: FileScanCancellation) {
        do {
            if let stats = try readDB?.stats() {
                DispatchQueue.main.async {
                    guard !runtime.cancelled else { return }
                    var current = stats
                    current.invalid = self.stats.invalid
                    current.seconds = self.stats.seconds
                    self.stats = current
                }
            }
        } catch {
            DispatchQueue.main.async { if !runtime.cancelled { self.indexStatus = error.localizedDescription } }
        }
    }
    private func cancelContent() {
        contentRetryAfter = .distantPast
        contentFailure = nil
        contentIndexing = false
        contentLifetime.cancel()
        contentLifetime = FileScanCancellation()
        pendingContentDrain?.cancel(); pendingContentDrain = nil
        pendingContentRefresh?.cancel(); pendingContentRefresh = nil
        // A native PDF call may still be returning. Keep its slot occupied so
        // toggling the module cannot accumulate concurrent extraction workers.
    }

    private func reportContentFailure(_ error: Error) {
        contentIndexing = false
        let message = "正文索引暂不可用：" + error.localizedDescription
        contentFailure = message
        contentRetryAfter = Date().addingTimeInterval(60)
        if !indexing { indexStatus = message }
        if localQueryResolved, includesQueryContents { publish() }
    }

    private func scheduleContentRefresh() {
        guard hasQuery, !queryIsBlank, includesQueryContents, pendingContentRefresh == nil else { return }
        let token = contentLifetime
        let work = DispatchWorkItem { [weak self] in
            guard let self, !token.cancelled else { return }
            self.pendingContentRefresh = nil
            if self.hasQuery, !self.queryIsBlank, self.includesQueryContents { self.refreshIndexedResults() }
        }
        pendingContentRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private var isContentIndexForeground: Bool {
        // The launcher can be visible without activating the application.
        NSApp?.windows.contains {
            $0.isVisible && !$0.isMiniaturized && $0.canBecomeKey && $0.occlusionState.contains(.visible)
        } == true
    }

    private func drainContent(after delay: Double = 0) {
        guard isRunning, options.enabled, options.contentSearch, !indexPaused,
              !restoringIndex, !contentBusy, pendingContentDrain == nil else { return }
        let token = contentLifetime
        let wait = max(delay, contentRetryAfter.timeIntervalSinceNow)
        if wait > 0 {
            let work = DispatchWorkItem { [weak self] in
                guard let self, !token.cancelled else { return }
                self.pendingContentDrain = nil
                self.drainContent()
            }
            pendingContentDrain = work
            DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
            return
        }
        contentBusy = true
        let limit = FileContentPacing.batchLimit(foreground: isContentIndexForeground,
                                                lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        let startedAt = ProcessInfo.processInfo.systemUptime
        let config = eventConfiguration
        let contentRoots = contentAuthorizedRoots
        #if KEYLANE_FILE_EVENT_TESTING
        let beforeCommit = testBeforeContentBatchCommit
        #endif
        writer.async { [weak self] in
            guard let self else { return }
            do {
                guard !token.cancelled, let db = self.writeDB else {
                    DispatchQueue.main.async { self.contentBusy = false; self.drainContent() }; return
                }
                let jobs = try db.nextContentJobs(limit: limit, certifiedOnly: true)
                guard !jobs.isEmpty else {
                    let next = try db.nextContentRetry(certifiedOnly: true)
                    let blocked = try db.hasEventDeferredContent()
                    db.releaseCachedPages()
                    DispatchQueue.main.async {
                        self.contentBusy = false
                        if !token.cancelled {
                            self.contentIndexing = false
                            self.contentFailure = nil
                            if self.indexStatus == "正在补充文件正文…" { self.indexStatus = blocked ? "部分文件正文等待文件或权限变化后重试。" : (next == nil ? "索引已更新" : "部分文件正文暂不可读，将稍后重试。") }
                            if self.localQueryResolved { self.publish() }
                            if let next { self.drainContent(after: max(0.1, next.timeIntervalSinceNow)) }
                        } else { self.drainContent() }
                    }
                    return
                }
                let batch = ContentBatch(token: token, jobs: jobs)
                self.activeContentBatch = batch
                DispatchQueue.main.async {
                    if !token.cancelled, !self.contentIndexing {
                        self.contentFailure = nil
                        self.contentIndexing = true
                        if !self.indexing, self.indexFailure == nil { self.indexStatus = "正在补充文件正文…" }
                        if self.localQueryResolved { self.publish() }
                    }
                }
                self.contentQueue.async {
                    var session = FileContentReader.Session()
                    var updates: [FileSearchIndex.ContentUpdate] = []
                    var bodyBytes = 0
                    let readStarted = ProcessInfo.processInfo.systemUptime
                    for job in jobs {
                        if token.cancelled { break }
                        // Bounded by each file's own extraction limit plus the
                        // group budget. Never split a document or drop a job.
                        if !updates.isEmpty && (bodyBytes >= FileContentPacing.softBodyByteLimit
                            || ProcessInfo.processInfo.systemUptime - readStarted >= FileContentPacing.softReadSeconds) { break }
                        if updates.count.isMultiple(of: FileContentPacing.readLimit), !updates.isEmpty {
                            session = FileContentReader.Session()
                        }
                        let update = autoreleasepool { () -> FileSearchIndex.ContentUpdate in
                            do {
                                let custom = self.contentExtractor.map { extractor in { try extractor(job, { token.cancelled }) } }
                                return .init(job: job, result: try Self.readIndexedBody(
                                    job, token: token, contentRoots: contentRoots, config: config, session: session, extraction: custom))
                            } catch {
                                let failure = FileContentReader.classify(error)
                                return .init(job: job, body: nil, failure: failure == .cancelled ? .transient : failure)
                            }
                        }
                        if token.cancelled { break }
                        bodyBytes += update.body?.utf8.count ?? 0
                        updates.append(update)
                    }
                    #if KEYLANE_FILE_EVENT_TESTING
                    beforeCommit?(updates)
                    #endif
                    // Early results in an extended group wait longer. Recheck
                    // the named entry and open permission off the SQLite writer
                    // without re-reading any text. SQL still checks revisions.
                    if updates.count > FileContentPacing.readLimit {
                        for index in updates.indices {
                            if token.cancelled { break }
                            let update = updates[index]
                            if index.isMultiple(of: FileContentPacing.readLimit) { session = FileContentReader.Session() }
                            updates[index] = autoreleasepool {
                                do {
                                    try session.validateForCommit(update, cancelled: { token.cancelled })
                                    return update
                                } catch {
                                    return .init(job: update.job, body: nil, failure: FileContentReader.classify(error))
                                }
                            }
                        }
                    }
                    let completed = updates
                    self.writer.async {
                        if self.activeContentBatch === batch { self.activeContentBatch = nil }
                        var applied = false
                        var failed = false
                        if !token.cancelled, let db = self.writeDB {
                            do {
                                // The row is still eligible. Ignore only its
                                // stale permission failure; a fresh batch will
                                // recheck the owner and proof before any read.
                                let current = completed.filter { update in
                                    !(update.body == nil && update.failure == .permission
                                      && batch.permissionRecovery[update.job.path]?.cancelled == false)
                                }
                                if !current.isEmpty {
                                    applied = try db.applyContent(current, isCancelled: { token.cancelled })
                                }
                                db.releaseCachedPages()
                            } catch {
                                failed = true
                                DispatchQueue.main.async { if !token.cancelled { self.reportContentFailure(error) } }
                            }
                        }
                        let changed = applied
                        let writeFailed = failed
                        DispatchQueue.main.async {
                            self.contentBusy = false
                            guard !token.cancelled else { self.drainContent(); return }
                            if changed { self.scheduleContentRefresh() }
                            let delay = FileContentPacing.delay(
                                batchSeconds: ProcessInfo.processInfo.systemUptime - startedAt,
                                foreground: self.isContentIndexForeground,
                                lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled, jobs: completed.count)
                            self.drainContent(after: writeFailed ? max(60, delay) : delay)
                        }
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.contentBusy = false
                    if !token.cancelled { self.reportContentFailure(error); self.drainContent(after: 60) }
                    else { self.drainContent() }
                }
            }
        }
    }

    private static func readIndexedBody(_ job: FileSearchIndex.ContentJob, token: FileScanCancellation,
                                        contentRoots: Set<String>, config: IndexEventConfiguration,
                                        session: FileContentReader.Session,
                                        extraction: (() throws -> String)?) throws -> FileContentReader.ReadResult {
        guard !token.cancelled else { throw CancellationError() }
        guard contentRoots.contains(job.root), FileSearchLocation.contains(job.path, in: job.root),
              job.path != job.root else { throw FileContentReader.Failure.unproved }
        return try session.readResult(job, cancelled: { token.cancelled }, allows: {
            var locations = FileSearchLocation(options: config.options, automaticExclusions: config.exclusions.map(\.path),
                                               restored: config.restored)
            return locations.includesDeferredContent(at: job.path, ownedBy: job.root)
        }, externalVolumes: config.options.externalVolumes, extraction: extraction)
    }

    private static func ownsScanPath(_ path: String, root: String, homeLibrary: String) -> Bool {
        FileIndexVolumeHistory.ownsIndexPath(path, root: root, skippedLibrary: homeLibrary)
    }

    private struct VolumeScanSeed {
        let volume: FileIndexVolumeHistory
        let eventID: UInt64
        let anchors: [FileIndexVolumeHistory.Anchor]
        let prior: FileSearchIndex.VolumeRecoveryRecord?
    }

    /// Exact, bounded targets. Nothing in this plan is committed before the
    /// stream passes its history barrier, witness and identity checks.
    private final class StartupVolumePlan {
        private let point: FileIndexVolumeHistory.Checkpoint
        private let classify: ([FileIndexVolumeReplay.Event]) -> IndexEventResult?
        private(set) var paths = Set<String>()
        private(set) var recursive = Set<String>()
        private(set) var permissionWakes = Set<String>()
        private(set) var anchors = FileIndexStartupAnchors()
        private(set) var hasWitness = false
        private var pathBytes = 0
        private(set) var failure: String?

        init(point: FileIndexVolumeHistory.Checkpoint, classify: @escaping ([FileIndexVolumeReplay.Event]) -> IndexEventResult?) {
            self.point = point
            self.classify = classify
        }

        func include(_ page: [FileIndexVolumeReplay.Event]) -> Bool {
            anchors.merge(page)
            if !hasWitness, let witnesses = point.anchors {
                hasWitness = page.contains { witnesses.contains(.init(eventID: $0.id, path: $0.path)) }
            }
            let changes = page.filter { $0.id > point.eventID }
            guard !changes.isEmpty else { return true }
            guard let classified = classify(changes), !classified.requiresFullScan else {
                failure = "classificationRequiresScan"
                return false
            }
            for path in classified.paths where paths.insert(path).inserted {
                pathBytes += path.utf8.count
                // Bound both Swift collection overhead and path payload per scope.
                guard paths.count <= 32_768, pathBytes <= 8 * 1_024 * 1_024 else {
                    failure = "planBudget"
                    return false
                }
            }
            recursive.formUnion(classified.recursivePaths.intersection(classified.paths))
            permissionWakes.formUnion(classified.permissionWakeDirectories.intersection(classified.paths))
            return true
        }
    }

    /// Lives only during startup collection. Enforce the bound before storing
    /// events and accept only the batch that spanned the history barrier.
    private final class StartupVolumeReplay {
        private let lock = NSLock()
        private var state: FileIndexVolumeReplay
        private var result: [FileIndexVolumeReplay.Event]?
        private var deliveredCount = 0
        private var stagedPages = 0
        private var stageFailure: String?
        private var plan: StartupVolumePlan?
        private var highest: UInt64?
        private var ended = false
        private let group: DispatchGroup
        private let started = DispatchTime.now()
        private var elapsedMS: UInt64 = 0

        init(volume: FileIndexVolumeHistory, eventID: UInt64, configuration: String,
             homeLibrary: String, checkpoint: FileIndexVolumeHistory.Checkpoint? = nil,
             plan: StartupVolumePlan? = nil, pageSize: Int = 8_192, group: DispatchGroup) {
            state = FileIndexVolumeReplay(volume: volume, since: eventID, configuration: configuration, limit: pageSize,
                                          startup: .init(skippedLibrary: homeLibrary, checkpoint: checkpoint))
            self.group = group
            self.plan = plan
            group.enter()
        }

        func receive(_ events: [FileIndexVolumeReplay.Event]) {
            lock.lock(); defer { lock.unlock() }
            guard !ended else { return }
            let plan = self.plan
            var stagedCount = 0
            var pages = 0
            defer { stagedPages += pages }
            switch state.receive(events, stage: { page in
                stagedCount += page.count
                pages += 1
                return plan?.include(page) == true
            }) {
            case .waiting:
                deliveredCount += stagedCount
                return
            case .reconcile:
                stageFailure = plan?.failure
                self.plan = nil
            case .apply(let tail, let ticket):
                if let plan, !plan.include(tail) {
                    stageFailure = plan.failure
                    self.plan = nil
                } else {
                    result = plan == nil ? tail : []
                    highest = ticket.eventID
                    deliveredCount += stagedCount + tail.count
                }
            }
            ended = true
            elapsedMS = (DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000
            group.leave()
        }

        func finish() -> ([FileIndexVolumeReplay.Event], UInt64)? {
            lock.lock(); defer { lock.unlock() }
            if !ended {
                ended = true
                plan = nil
                elapsedMS = (DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000
                group.leave()
            }
            guard let result, let highest else { return nil }
            return (result, highest)
        }

        func takePlan() -> StartupVolumePlan? {
            lock.lock(); defer { lock.unlock() }
            let prepared = plan
            plan = nil
            return prepared
        }

        // Read after finish: late callbacks are fenced off by the same lock.
        var diagnostic: VolumeReplayDiagnostic {
            lock.lock(); defer { lock.unlock() }
            return .init(reason: stageFailure ?? state.failure?.rawValue ?? (result == nil ? "historyTimeout" : "historyReceived"),
                         elapsedMS: elapsedMS, raw: state.rawCount, delivered: result == nil ? 0 : deliveredCount,
                         oversized: state.oversizedCallbackCount, stagedPages: stagedPages)
        }
    }

    private struct VolumeReplayDiagnostic {
        var reason: String
        var elapsedMS: UInt64 = 0
        var raw = 0
        var delivered = 0
        var oversized = 0
        var stagedPages = 0
    }

    private static func volumeDiagnosticScope(_ root: String, home: String, ordinal: Int) -> String {
        if root == home { return "home" }
        if root == "/Applications" { return "applications" }
        if root == home + "/Library/Mobile Documents/com~apple~CloudDocs" { return "icloudDrive" }
        return "other-\(ordinal)"
    }

    private static func waitForVolumeReplay(_ group: DispatchGroup, token: FileScanCancellation,
                                            watcher: FileScanCancellation, deadline: DispatchTime) {
        while !token.cancelled, !watcher.cancelled, .now() < deadline {
            if group.wait(timeout: min(deadline, .now() + .milliseconds(50))) == .success { return }
        }
    }

    private static func recentVolumeAnchors(_ events: [FileIndexVolumeReplay.Event]) -> [FileIndexVolumeHistory.Anchor] {
        var selection = FileIndexStartupAnchors()
        selection.merge(events)
        return selection.anchors
    }

    private static func seedVolumeBaselines(_ volumes: [String: FileIndexVolumeHistory],
                                            token: FileScanCancellation, watcher: FileScanCancellation,
                                            homeLibrary: String) -> [String: VolumeScanSeed] {
        let queue = DispatchQueue(label: "org.keylane.file-index.volume-seed", qos: .utility)
        var hints: [(FileIndexVolumeHistory, UInt64)] = []
        for volume in volumes.values where !token.cancelled && !watcher.cancelled {
            let estimate = volume.currentEventID()
            // The host number is only a bounded search hint on platforms where
            // the per-device time API returns zero. It is NEVER saved or used
            // to validate a checkpoint. Only a real scoped device event is.
            let hint = estimate > 0 ? estimate : FSEventsGetCurrentEventId()
            guard hint > 0, hint < UInt64.max else { continue }
            hints.append((volume, hint))
        }
        var seeds: [String: VolumeScanSeed] = [:]
        var pending = hints
        var selections: [String: FileIndexStartupAnchors] = [:]
        var previousStarts: [String: UInt64] = [:]
        let deadline = DispatchTime.now() + .seconds(3)
        let logger = Logger(subsystem: "org.keylane.launcher", category: "file-index-diagnostics")
        for width in FileIndexVolumeReplay.startupSeedLookbacks {
            guard !pending.isEmpty, !token.cancelled, !watcher.cancelled, .now() < deadline else { break }
            let group = DispatchGroup()
            var probes: [(FileIndexVolumeHistory, UInt64, StartupVolumeReplay, FileIndexDeviceEventStream)] = []
            for (volume, hint) in pending {
                let start = max(1, hint > width ? hint - width : 1)
                guard previousStarts[volume.identity.path] != start else { continue }
                previousStarts[volume.identity.path] = start
                let replay = StartupVolumeReplay(volume: volume, eventID: start, configuration: "",
                                                 homeLibrary: homeLibrary, group: group)
                if let stream = FileIndexDeviceEventStream(volume: volume, since: start, queue: queue, receive: replay.receive) {
                    probes.append((volume, hint, replay, stream))
                } else { _ = replay.finish() }
            }
            if !probes.isEmpty {
                waitForVolumeReplay(group, token: token, watcher: watcher, deadline: min(deadline, .now() + .seconds(1)))
            }
            pending = []
            let previouslySeeded = seeds.count
            for (volume, hint, replay, stream) in probes {
                let received = replay.finish()
                stream.stop()
                let root = volume.identity.path
                guard !token.cancelled, !watcher.cancelled else { continue }
                guard volume.isCurrent() else {
                    seeds.removeValue(forKey: root)
                    continue
                }
                guard let (events, _) = received else { continue }
                var selection = selections[root] ?? FileIndexStartupAnchors()
                selection.merge(events)
                selections[root] = selection
                if let newest = selection.anchors.first {
                    seeds[root] = .init(volume: volume, eventID: newest.eventID, anchors: selection.anchors, prior: nil)
                }
                // Continue a valid but sparse probe. A failed/overflowing
                // wider window never discards a successful narrower seed.
                if selection.needsMore { pending.append((volume, hint)) }
            }
            let anchorCount = seeds.values.reduce(0) { $0 + $1.anchors.count }
            logger.info("volume_seed lookback=\(width) probes=\(probes.count) seeded=\(seeds.count - previouslySeeded) sparse=\(pending.count) anchors=\(anchorCount)")
        }
        guard !token.cancelled, !watcher.cancelled else { return [:] }
        return seeds
    }

    private var usesNativeVolumeRecovery: Bool {
        #if KEYLANE_FILE_EVENT_TESTING
        if testDisableVolumeRecovery { return false }
        #endif
        return watchEnabled && durableHistoryDomain == nil
    }

    private func startInitialIndex() {
        guard usesNativeVolumeRecovery, !indexPaused, !authorizedRoots.isEmpty else { startIndex(); return }
        let snapshot = eventConfiguration
        let token = cancellation
        #if KEYLANE_FILE_EVENT_TESTING
        let replayPageSize = testStartupReplayPageSize
        #else
        let replayPageSize = 8_192
        #endif
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library").path
        // The ordinary host stream overlaps the short device-history reads;
        // an event that lands after HistoryDone still enters the live inbox.
        startWatch()
        guard let watcher = watchLifetime else { startIndex(reason: "volume-live-unavailable"); return }
        restoringIndex = true
        indexStatus = "正在恢复文件变化…"
        eventQueue.async { [weak self] in
            guard let self, !token.cancelled, !watcher.cancelled else { return }
            let roots = snapshot.options.roots
            let exclusions = snapshot.exclusions.map(\.path)
            let eligible = roots.count <= 16 ? FileIndexVolumeHistory.eligibleRoots(roots, skippedLibrary: library) : [:]
            let group = DispatchGroup()
            let queue = DispatchQueue(label: "org.keylane.file-index.volume-replay", qos: .utility)
            let fingerprint = try? Self.nativeRecoveryConfiguration(options: snapshot.options, restored: snapshot.restored, exclusions: exclusions)
            var streams: [String: (FileIndexVolumeHistory, FileSearchIndex.VolumeRecoveryRecord, StartupVolumeReplay, FileIndexDeviceEventStream)] = [:]
            var seeds: [String: VolumeScanSeed] = [:]
            var diagnostics: [String: VolumeReplayDiagnostic] = [:]
            for (root, volume) in eligible where !token.cancelled && !watcher.cancelled {
                let point = try? self.writer.sync { try self.writeDB?.volumeRecovery(root: root) }
                guard let fingerprint else { diagnostics[root] = .init(reason: "configurationUnavailable"); continue }
                guard let point else { diagnostics[root] = .init(reason: "checkpointUnavailable"); continue }
                guard FileSearchIndex.volumeExclusionsToReconcile(from: point.point.configuration, to: fingerprint, root: root)?.isEmpty == true else {
                    diagnostics[root] = .init(reason: "configurationChanged")
                    continue
                }
                guard let id = volume.replayPosition(point.point, configuration: point.point.configuration, upperEventID: UInt64.max - 1) else {
                    diagnostics[root] = .init(reason: "invalidCheckpoint")
                    continue
                }
                guard let anchors = point.point.anchors, !anchors.isEmpty, anchors.count <= FileIndexStartupAnchors.maximum,
                      let oldest = anchors.map(\.eventID).min(), oldest > 1,
                      anchors.allSatisfy({ $0.eventID <= id && Self.ownsScanPath($0.path, root: root, homeLibrary: library) }) else {
                    diagnostics[root] = .init(reason: "invalidAnchors")
                    continue
                }
                // HistoryDone can echo an arbitrary future sinceWhen. Replay
                // from just before our real anchor and require it in the data.
                let plan = StartupVolumePlan(point: point.point) { changes in
                    guard !token.cancelled, !watcher.cancelled else { return nil }
                    let batch = IndexEventBatch(paths: changes.map(\.path) as CFArray, flags: changes.map(\.flags),
                                                date: Date(), eventID: 0, historical: true)
                    return Self.classifyEvents([batch], configuration: snapshot, churn: [:], lifetime: token)
                }
                let replay = StartupVolumeReplay(volume: volume, eventID: oldest - 1, configuration: fingerprint,
                                                 homeLibrary: library, checkpoint: point.point, plan: plan, pageSize: replayPageSize, group: group)
                if let stream = FileIndexDeviceEventStream(volume: volume, since: oldest - 1, queue: queue, receive: replay.receive) {
                    streams[root] = (volume, point, replay, stream)
                } else {
                    _ = replay.finish()
                    diagnostics[root] = .init(reason: "streamUnavailable")
                }
            }
            if !streams.isEmpty { Self.waitForVolumeReplay(group, token: token, watcher: watcher, deadline: .now() + .seconds(3)) }
            var paths = Set(roots), recursive = Set(roots)
            var permissionWakeDirectories = Set<String>()
            var replayed = 0
            for (root, stream) in streams {
                let (volume, prior, replay, source) = stream
                let received = replay.finish()
                source.stop()
                var diagnostic = replay.diagnostic
                defer { diagnostics[root] = diagnostic }
                guard !token.cancelled, !watcher.cancelled, let (_, high) = received, let plan = replay.takePlan() else { continue }
                guard volume.isCurrent() else { diagnostic.reason = "identityChanged"; continue }
                guard plan.hasWitness else { diagnostic.reason = "missingAnchor"; continue }
                guard high >= prior.point.eventID else { diagnostic.reason = "belowCheckpoint"; continue }
                diagnostic.reason = "proved"
                permissionWakeDirectories.formUnion(plan.permissionWakes)
                paths.remove(root); recursive.remove(root)
                paths.formUnion(plan.paths.filter { $0 != root || plan.recursive.contains(root) })
                let retries = prior.retryPaths.filter { Self.ownsScanPath($0, root: root, homeLibrary: library) }
                paths.formUnion(retries)
                recursive.formUnion(plan.recursive)
                recursive.formUnion(retries)
                seeds[root] = .init(volume: volume, eventID: high, anchors: plan.anchors.anchors, prior: prior)
                replayed += 1
            }
            let fallback = eligible.filter { seeds[$0.key] == nil }
            if !fallback.isEmpty {
                seeds.merge(Self.seedVolumeBaselines(fallback, token: token, watcher: watcher, homeLibrary: library)) { current, _ in current }
            }
            guard !token.cancelled, !watcher.cancelled else { return }
            let logger = Logger(subsystem: "org.keylane.launcher", category: "file-index-diagnostics")
            let home = String(library.dropLast("/Library".count))
            for (offset, root) in roots.prefix(16).enumerated() {
                let scope = Self.volumeDiagnosticScope(root, home: home, ordinal: offset + 1)
                let entry = diagnostics[root] ?? .init(reason: "ineligible")
                let outcome = entry.reason == "proved" ? "proved" : (seeds[root] == nil ? "scanWithoutSeed" : "scanWithSeed")
                logger.info("volume_replay_scope scope=\(scope, privacy: .public) outcome=\(outcome, privacy: .public) reason=\(entry.reason, privacy: .public) elapsed_ms=\(entry.elapsedMS, privacy: .public) raw=\(entry.raw, privacy: .public) delivered=\(entry.delivered, privacy: .public) oversized=\(entry.oversized, privacy: .public) staged_pages=\(entry.stagedPages, privacy: .public)")
            }
            logger.info(
                "volume_replay scopes=\(roots.count) eligible=\(eligible.count) probed=\(streams.count) proved=\(replayed) seeded=\(seeds.count - replayed)")
            let targets = paths, descendants = recursive, startupSeeds = seeds, proven = replayed
            let permissionWakes = permissionWakeDirectories
            DispatchQueue.main.async {
                guard self.cancellation === token, !token.cancelled, self.watchLifetime === watcher, !watcher.cancelled else { return }
                let latest = self.eventConfiguration
                guard latest.options == snapshot.options, latest.restored == snapshot.restored,
                      latest.exclusions.map(\.path) == exclusions else { self.startIndex(reason: "volume-configuration-changed"); return }
                if proven == 0 {
                    self.scanIndex(reason: "volume-baseline", startupVolumes: startupSeeds)
                } else {
                    self.scanIndex(paths: targets, recursivePaths: descendants, reason: "volume-recovery", startupVolumes: startupSeeds)
                    self.wakePermissionContent(in: permissionWakes, watcher: watcher)
                }
            }
        }
    }

    func startIndex(force: Bool = false, reason: String = "request") {
        dirtyPaths.removeAll(); dirtyRecursivePaths.removeAll()
        scanIndex(force: force, reason: reason)
    }

    private func scanIndex(paths: Set<String>? = nil, recursivePaths: Set<String>? = nil, force: Bool = false,
                           reason: String = "file-events", startupVolumes: [String: VolumeScanSeed]? = nil) {
        guard isRunning, options.enabled else { return }
        guard !indexPaused else {
            indexStatus = "本地索引已暂停，仍可搜索已有条目。"
            return
        }
        #if KEYLANE_FILE_EVENT_TESTING
        if paths == nil { testFullIndexScans += 1 }
        #endif
        didStart = true; cancellation.cancel(); let token = FileScanCancellation(); cancellation = token
        let config = authorizedOptions; let automatic = automaticExclusions.map(\.path)
        let usesNativeVolumeRecoveryForScan = usesNativeVolumeRecovery
        let seedNativeBaseline = usesNativeVolumeRecoveryForScan && paths == nil && startupVolumes == nil
        let exclusions = config.excludedPaths + automatic; let restored = restored
        let historyDomain = durableHistoryDomain
        let eventID = historyDomain == nil ? 0 : (paths == nil ? freshIndexEventID() : acceptedEventID)
        acceptedEventID = watchLifetime == nil ? eventID : max(acceptedEventID, eventID)
        if eventID > 0 { startWatch(since: eventID) } else { startWatch() }
        let lifetime = watchLifetime
        let canCheckpoint = eventID > 0 && lifetime != nil && (paths == nil || checkpointReady)
        if paths == nil { liveBaselineReady = false }
        #if KEYLANE_FILE_EVENT_TESTING
        let scanStartBarrier = testScanStartBarrier
        let checkpointBarrier = testCheckpointBarrier
        let checkpointResult = testCheckpointResult
        #endif
        let requiredConfigurations: Set<String>? = paths == nil || !canCheckpoint ? nil : Set(
            [checkpointConfiguration, checkpointLegacyConfiguration].compactMap { $0 })
        let contentRoots = contentAuthorizedRoots
        let previousRepairs = pendingRepairPaths
        checkpointReady = false
        restoringIndex = false
        indexFailure = nil
        indexing = true; indexStatus = paths == nil ? "正在建立文件索引…" : "正在更新文件索引…"; inaccessible = []
        // The shallow predicate still gates cursor retention; broader scans
        // use the same scratch storage without changing recovery semantics.
        let shallowLiveScan = reason == "file-events" && startupVolumes == nil && !force
            && paths != nil && recursivePaths?.isEmpty == true
            && paths?.isDisjoint(with: config.roots) == true
        // Seen markers are needed only while this scan is alive. A cancelled
        // or interrupted reconciliation is recovered by its guarded checkpoint,
        // never by resuming scratch marks from a previous process.
        let revalidatesStartupBodies = startupVolumes != nil && paths != nil
        // A real write can preserve size and mtime. Check identity only for
        // explicit live paths, not every unchanged descendant of a repair.
        let exactLiveTargets = reason == "file-events" && startupVolumes == nil ? paths ?? [] : []
        let session = FileScanSession(token: token, options: config,
                                      usesTransientSeen: true,
                                      protectsVolumeRecovery: usesNativeVolumeRecoveryForScan,
                                      revalidatesBodies: revalidatesStartupBodies)
        scanSession = session
        scanWork.submit { [weak self] _ in
            guard let self else { return }
            var endBulkWrite: (() -> Void)?
            defer {
                self.writer.sync {
                    if session.usesTransientSeen {
                        session.transientSeenFinished = true
                        try? self.writeDB?.discardTransientSeen(epoch: session.epoch)
                    }
                    endBulkWrite?()
                    if session.usesTransientSeen { self.writeDB?.releaseCachedPages() }
                }
            }
            guard !token.cancelled else { return }
            func write<T>(_ body: (FileSearchIndex) throws -> T) throws -> T {
                try self.writer.sync {
                    guard !token.cancelled, let db = self.writeDB else { throw CancellationError() }
                    return try body(db)
                }
            }
            if paths == nil, !config.contentSearch {
                endBulkWrite = try? write { db -> (() -> Void)? in
                    guard let old = db.beginFilenameBulkWrite() else { return nil }
                    return { [weak db] in db?.endFilenameBulkWrite(restoring: old) }
                }
            }
            // Coalesce startup targets only after routing them to their owner.
            // A home-root scan skips Library and cannot absorb an explicit
            // iCloud recovery path under it.
            let paths = paths.map { startupVolumes == nil ? Self.coalescedIndexPaths($0, recursive: recursivePaths) : Array($0) }
            var repairPaths: Set<String> = []
            if let paths {
                let targets = Set(paths)
                let recursiveTargets = recursivePaths.map { targets.intersection($0) } ?? targets
                repairPaths = previousRepairs.filter { path in
                    !targets.contains(path) && !Self.hasAncestor(path, in: recursiveTargets)
                }
            }
            #if KEYLANE_FILE_EVENT_TESTING
            scanStartBarrier?()
            guard !token.cancelled else { return }
            #endif
            let homeLibrary = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library").path
            var seeds = startupVolumes ?? [:]
            if seedNativeBaseline, let lifetime, !lifetime.cancelled, config.roots.count <= 16 {
                let eligible = FileIndexVolumeHistory.eligibleRoots(config.roots, skippedLibrary: homeLibrary)
                seeds = Self.seedVolumeBaselines(eligible, token: token, watcher: lifetime, homeLibrary: homeLibrary)
            }
            let retainingNativeCursor = startupVolumes == nil && paths != nil && reason == "file-events"
                && usesNativeVolumeRecoveryForScan && !force
            if retainingNativeCursor, let paths, let lifetime, !lifetime.cancelled,
               let fingerprint = try? Self.nativeRecoveryConfiguration(options: config, restored: restored, exclusions: automatic) {
                for root in config.roots where paths.contains(where: { Self.ownsScanPath($0, root: root, homeLibrary: homeLibrary) }) {
                    guard let prior = try? write({ try $0.volumeRecovery(root: root) }),
                          FileSearchIndex.volumeExclusionsToReconcile(from: prior.point.configuration, to: fingerprint, root: root) != nil,
                          let anchors = prior.point.anchors, !anchors.isEmpty,
                          let volume = FileIndexVolumeHistory(authorizedRoot: root), volume.identity == prior.point.identity else { continue }
                    // Replay may revisit our changes. Do not advance to a
                    // host event ID or invent proof for an unverified scope.
                    seeds[root] = .init(volume: volume, eventID: prior.point.eventID, anchors: anchors, prior: prior)
                }
            }
            var nativeScans: [(VolumeScanSeed, FileSearchIndex.VolumeRecoveryScan)] = []
            defer {
                self.writer.sync {
                    session.nativePatchSealed = true
                    for (_, scan) in nativeScans { self.writeDB?.abandonVolumeRecovery(scan) }
                    session.nativeVolumeScans.removeAll()
                }
            }
            do {
                for (root, seed) in seeds {
                    if let scan = try write({ db in
                        let scan = try db.beginVolumeRecovery(root: root, requiring: seed.prior,
                            retainingPriorDuringShallowReplay: shallowLiveScan && retainingNativeCursor)
                        session.nativeVolumeScans[root] = scan
                        return scan
                    }) {
                        nativeScans.append((seed, scan))
                    } else if seed.prior != nil && !retainingNativeCursor {
                        DispatchQueue.main.async {
                            guard self.cancellation === token, !token.cancelled else { return }
                            self.startIndex(reason: "volume-checkpoint-changed")
                        }
                        return
                    }
                }
            } catch {
                DispatchQueue.main.async { if !token.cancelled { self.reportIndexFailure(error) } }
                return
            }
            let recoveryScan: FileSearchIndex.RecoveryScan
            do {
                guard let opened = try write({ try $0.beginRecoveryScan(requiring: requiredConfigurations, historyDomain: historyDomain) }) else {
                    DispatchQueue.main.async {
                        guard self.cancellation === token, !token.cancelled else { return }
                        self.startIndex(reason: "incomplete-checkpoint")
                    }
                    return
                }
                recoveryScan = opened
                if session.usesTransientSeen {
                    try write { try $0.prepareTransientSeen(epoch: session.epoch) }
                }
            } catch {
                DispatchQueue.main.async { if !token.cancelled { self.reportIndexFailure(error) } }
                return
            }
            let initialFingerprint = canCheckpoint ? try? Self.recoveryConfiguration(options: config, restored: restored, exclusions: automatic) : nil
            defer { try? write { $0.releaseCachedPages() } }
            let scanStart = Date()
            let logger = Logger(subsystem: "org.keylane.launcher", category: "file-index-diagnostics")
            var scanSucceeded = false
            var processed = 0
            let scanKind = paths == nil ? "full" : "incremental"
            let targetCount = paths?.count ?? config.roots.count
            logger.info("scan_begin kind=\(scanKind, privacy: .public) reason=\(reason, privacy: .public) forced=\(force) targets=\(targetCount) recursive_targets=\(recursivePaths?.count ?? targetCount)")
            defer {
                let elapsed = Date().timeIntervalSince(scanStart)
                let d = self.writer.sync { self.writeDB?.writeDiagnostics }
                if let d {
                    logger.info("scan_end kind=\(scanKind, privacy: .public) cancelled=\(token.cancelled) succeeded=\(scanSucceeded) seconds=\(elapsed) processed=\(processed) lifetime_metadata_checks=\(d.metadataChecks) lifetime_metadata_writes=\(d.metadataWrites) lifetime_metadata_skips=\(d.metadataSkips) lifetime_seen_writes=\(d.seenWrites) lifetime_content_writes=\(d.contentWrites) lifetime_content_skips_or_stale=\(d.contentSkips) lifetime_content_deferrals=\(d.contentDeferrals) lifetime_transactions=\(d.transactions) lifetime_subtree_vm_steps=\(d.subtreeReconcileSteps)")
                }
            }
            let start = Date(); var lastProgress = Date.distantPast; var invalid = 0; var denied: [String] = []; var auto: [AutomaticFileExclusion] = []
            let epoch = session.epoch
            let ignoresFile = FileSearchRules.pathFilter(config.ignorePatterns)
            let ignoresDirectory = FileSearchRules.pathFilter(config.ignorePatterns, directory: true)
            // An incremental batch can contain many siblings. Reuse rule
            // snapshots only within this batch; a subsequent event sees new rules.
            var ruleSnapshots: [String: [FileSearchRules.IgnoreRule]] = [:]
            var ruleBudget = 1_048_576
            var ruleReads = 0
            func readRules(_ directory: URL) -> [FileSearchRules.IgnoreRule] {
                let key = directory.path
                if let cached = ruleSnapshots[key] { return cached }
                ruleReads += 1
                let rules = FileSearchRules.readIgnoreRules(in: directory)
                if paths != nil, ruleSnapshots.count < 256 {
                    let cost = rules.reduce(key.utf8.count) { $0 + 128 + $1.pattern.utf8.count }
                    if cost <= ruleBudget {
                        ruleBudget -= cost
                        ruleSnapshots[key] = rules
                    }
                }
                return rules
            }
            defer { logger.info("scan_rules reads=\(ruleReads) cached_directories=\(ruleSnapshots.count)") }
            do {
                if paths == nil {
                    if !config.contentSearch { try write { try $0.clearBodies() } }
                    if !config.keepRemovedVolumes { try write { try $0.removeUnavailableVolumes() } }
                }
                let targets = config.roots.flatMap { root -> [(String, String?)] in
                    guard let paths else { return [(root, nil)] }
                    let owned = paths.filter { Self.ownsScanPath($0, root: root, homeLibrary: homeLibrary) }
                    let selected = startupVolumes == nil ? owned : Self.coalescedIndexPaths(Set(owned), recursive: recursivePaths)
                    return selected.map { (root, $0 == root ? nil : $0) }
                }
                let keys: Set<URLResourceKey> = [.isDirectoryKey,.isSymbolicLinkKey,.contentModificationDateKey,.volumeURLKey,.volumeIsLocalKey,.volumeIsRemovableKey,.volumeIsInternalKey]
                func excluded(_ url: URL, directory: Bool, rules: [FileSearchRules.IgnoreRule]) -> Bool {
                    let path = url.path
                    let ignoresPath = directory ? ignoresDirectory : ignoresFile
                    return (!config.includeHidden && url.lastPathComponent.hasPrefix("."))
                        || exclusions.contains { path == $0 || path.hasPrefix($0 + "/") }
                        || ignoresPath(path, url.lastPathComponent)
                        || FileSearchRules.ignored(url, directory: directory, patterns: [], rules: rules)
                }
                for (root, subtree) in targets {
                    let recursiveEntry = subtree.map { recursivePaths?.contains($0) ?? true } ?? true
                    var retainedDirectoryEntry = false
                    if token.cancelled { return }
                    let certification = FileContentReader.Session()
                    let canCertify = config.contentSearch && contentRoots.contains(root) && certification.pinScope(root, cancelled: { token.cancelled })
                    let rootURL = URL(fileURLWithPath: root)
                    guard FileManager.default.fileExists(atPath: root) else {
                        if !config.keepRemovedVolumes { try write { try $0.removeScope(root) } }
                        repairPaths.insert(root)
                        continue
                    }
                    let entry = subtree.map { URL(fileURLWithPath: $0) }
                    let firstDirectory = entry?.deletingLastPathComponent() ?? rootURL
                    var inheritedRules: [FileSearchRules.IgnoreRule] = []
                    if let subtree {
                        var ancestors: [URL] = []
                        var ancestor = firstDirectory
                        while ancestor.path != root {
                            ancestors.append(ancestor)
                            ancestor.deleteLastPathComponent()
                        }
                        var blocked = false
                        var inaccessibleAncestor = false
                        for parent in [rootURL] + ancestors.reversed() {
                            if parent.path != root {
                                if excluded(parent, directory: true, rules: inheritedRules)
                                    || (parent.path == homeLibrary && root != homeLibrary) || parent.pathExtension == "app"
                                    || (FileIndexExclusionPolicy.isKnownCache(parent)
                                        && !restored.contains(parent.path)) {
                                    blocked = true; break
                                }
                                do {
                                    let metadata = try parent.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                                    if metadata.isDirectory != true || metadata.isSymbolicLink == true { blocked = true; break }
                                } catch {
                                    if Self.isMissing(error) { blocked = true }
                                    else { inaccessibleAncestor = true }
                                    break
                                }
                            }
                            if config.useIgnoreFiles && parent.path != firstDirectory.path {
                                inheritedRules += readRules(parent)
                            }
                        }
                        if inaccessibleAncestor {
                            repairPaths.insert(firstDirectory.path)
                            invalid += 1
                            if denied.count < 24 { denied.append(firstDirectory.path) }
                            continue
                        }
                        if blocked { try write { try $0.removeUnseen(root: root, subtree: subtree, epoch: epoch) }; continue }
                    }
                    // Keep only pending paths and inherited rules. Enumerated URLs can
                    // carry prefetched resource values for each file and directory.
                    var queue: [(path: String, rules: [FileSearchRules.IgnoreRule])?] = [(firstDirectory.path, inheritedRules)]
                    var position = 0
                    var complete = true
                    var explicitEntry = entry
                    while position < queue.count && !token.cancelled {
                        let (path, inherited) = queue[position]!
                        queue[position] = nil
                        position += 1
                        if position >= 1024 && position >= queue.count - position {
                            queue.removeFirst(position)
                            position = 0
                        }
                        let pendingEntry = explicitEntry
                        explicitEntry = nil
                        try autoreleasepool {
                            #if KEYLANE_FILE_EVENT_TESTING
                            self.testBeforeScanDirectory?(path)
                            #endif
                            guard !token.cancelled else { return }
                            let wasRemoved = try write { _ in session.isRemoved(path) }
                            guard !wasRemoved else { return }
                            let directory = URL(fileURLWithPath: path, isDirectory: true)
                            var rules = inherited; if config.useIgnoreFiles { rules += readRules(directory) }
                            var readFailure: URL?
                            var children: AnyIterator<URL>
                            if let pendingEntry {
                                var next: URL? = pendingEntry
                                children = AnyIterator { defer { next = nil }; return next }
                            } else {
                                #if KEYLANE_FILE_EVENT_TESTING
                                self.testBeforeEnumeratingDirectory?(path)
                                #endif
                                var flags: FileManager.DirectoryEnumerationOptions = [.skipsSubdirectoryDescendants]
                                if !config.includeHidden { flags.insert(.skipsHiddenFiles) }
                                if let iterator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: Array(keys),
                                    options: flags, errorHandler: { url, _ in readFailure = url; return false }) {
                                    let names = directory.path == FileManager.default.homeDirectoryForCurrentUser.path
                                        ? ["Downloads", "Desktop", "Documents"] : []
                                    var priority = names.makeIterator()
                                    children = AnyIterator {
                                        if let name = priority.next() { return directory.appendingPathComponent(name, isDirectory: false) }
                                        while let child = iterator.nextObject() as? URL {
                                            if !names.contains(child.lastPathComponent) { return child }
                                        }
                                        return nil
                                    }
                                } else { readFailure = directory; children = AnyIterator { nil } }
                            }
                            var staged: [FileIndexRecord] = []
                            func commitStaged() throws {
                                guard !staged.isEmpty else { return }
                                #if KEYLANE_FILE_EVENT_TESTING
                                self.testBeforeCommitMetadata?(path)
                                #endif
                                // Snapshot metadata needs on the serial writer, but
                                // certify directory/file identities on this scan queue.
                                typealias Preparation = (needsProof: Bool, reuseCandidate: FileContentReader.Proof?)
                                let preparation: [Preparation] = canCertify ? try write { db in
                                    try staged.map { record in
                                        if session.supersedes(record.path) { return (false, nil) }
                                        let revalidate = revalidatesStartupBodies || exactLiveTargets.contains(record.path)
                                        let needs = try db.needsContentProof(record, root: root, contentSearch: config.contentSearch,
                                                                             force: force || revalidate)
                                        let candidate = needs && revalidate && !force
                                            ? try db.verifiedBodyProof(path: record.path, root: root) : nil
                                        return (needs, candidate)
                                    }
                                } : Array(repeating: (false, nil), count: staged.count)
                                let prepared = zip(staged, preparation).map { record, preparation in
                                    (record, preparation.needsProof ? certification.certify(
                                        path: record.path, owner: root, modified: record.modified,
                                        reuseCandidate: preparation.reuseCandidate, externalVolumes: config.externalVolumes,
                                        cancelled: { token.cancelled }) : nil)
                                }
                                try write { db in
                                    try db.transaction {
                                        for (record, proof) in prepared where !session.supersedes(record.path) {
                                            guard !token.cancelled else { throw CancellationError() }
                                            try db.stagePreparedMetadata(record, root: root, epoch: epoch,
                                                                 contentSearch: config.contentSearch, force: force,
                                                                 revalidateUnchangedBody: revalidatesStartupBodies || exactLiveTargets.contains(record.path),
                                                                 wakeFromEvent: subtree == record.path, proof: proof,
                                                                 isCancelled: { token.cancelled })
                                            processed += 1
                                        }
                                        guard !token.cancelled else { throw CancellationError() }
                                    }
                                }

                                staged.removeAll(keepingCapacity: true)
                            }
                            // Release URL/property snapshots every 64 entries. Filesystem
                            // reads never hold the database queue or a write transaction.
                            while !token.cancelled {
                                let hadBatch = try autoreleasepool { () throws -> Bool in
                                    var batch: [URL] = []
                                    for _ in 0..<64 {
                                        guard let child = children.next() else { break }
                                        batch.append(child)
                                    }
                                    guard !batch.isEmpty else { return false }
                                    if config.enforceDiskSpace {
                                        let free = self.availableCapacity(self.databaseURL.deletingLastPathComponent())
                                        let estimate = Int64(batch.count * (config.contentSearch ? 102_400 : 1024)) + 128 * 1024 * 1024
                                        guard free > estimate else { throw FileIndexError.diskSpace }
                                    }
                                    var records: [FileIndexRecord] = []
                                    for url in batch {
                                        guard !token.cancelled else { throw CancellationError() }
                                        let value: URLResourceValues
                                        do { value = try url.resourceValues(forKeys: keys) }
                                        catch {
                                            // A dangling symlink can report a missing target even
                                            // though the directory entry still exists. Retain it
                                            // for repair rather than deleting its saved record.
                                            if Self.isMissing(error), (try? FileManager.default.attributesOfItem(atPath: url.path)) == nil { continue }
                                            repairPaths.insert(url.path)
                                            invalid += 1; complete = false; continue
                                        }
                                        let isDir = value.isDirectory == true; let symlink = value.isSymbolicLink == true; let path = url.path
                                        guard !excluded(url, directory: isDir, rules: rules) else { continue }
                                        if !config.externalVolumes && (value.volumeIsLocal == false || value.volumeIsRemovable == true || value.volumeIsInternal == false) { continue }
                                        if isDir && path == homeLibrary && root != homeLibrary { continue } // iCloud is a separate explicit scope.
                                        if isDir && FileIndexExclusionPolicy.isKnownCache(url) && !restored.contains(path) {
                                            auto.append(.init(path: path, reason: "构建输出或依赖缓存", events: 0)); continue
                                        }
                                        let record = FileIndexRecord(path:path,name:url.lastPathComponent,volume:value.volume?.path ?? "/",modified:value.contentModificationDate?.timeIntervalSince1970 ?? 0,directory:isDir,symlink:symlink,external:value.volumeIsLocal == false || value.volumeIsRemovable == true || value.volumeIsInternal == false)
                                        records.append(record)
                                        if path == subtree, isDir, !symlink {
                                            retainedDirectoryEntry = true
                                            // Detect permission loss without opening or walking children.
                                            // Keep the old subtree and record where to retry on recovery.
                                            if !recursiveEntry, url.pathExtension.lowercased() != "app",
                                               Self.directoryAccessDenied(path) {
                                                repairPaths.insert(path); invalid += 1
                                                if denied.count < 24 { denied.append(path) }
                                            }
                                        }
                                        if recursiveEntry && isDir && !symlink && url.pathExtension != "app" { queue.append((path, rules)) }
                                    }
                                    staged.append(contentsOf: records)
                                    if staged.count >= 256 { try commitStaged() }
                                    return true
                                }
                                if !hadBatch { break }
                            }
                            try commitStaged()
                            if let failure = readFailure {
                                invalid += 1; complete = false; repairPaths.insert(failure.path)
                                if denied.count < 24 { denied.append(failure.path) }
                            }
                        }
                        if Date().timeIntervalSince(lastProgress) >= 1 {
                            lastProgress = Date(); let count = processed
                            DispatchQueue.main.async { if self.cancellation === token, !token.cancelled {
                                self.indexStatus = "正在索引：\(count)项"
                                self.pendingContentDrain?.cancel(); self.pendingContentDrain = nil
                                self.drainContent()
                                if self.lastPublished.isEmpty && !self.queryIsBlank && FileSearchLocation.typedURL(self.currentQuery) == nil
                                    && !self.isSearching { self.refreshIndexedResults() }
                            } }
                        }
                    }
                    if token.cancelled { return }
                    if let subtree, !recursiveEntry, retainedDirectoryEntry {
                        // Metadata-only directory events must not age out descendants.
                        try write { try $0.removeUnseenEntry(root: root, path: subtree, epoch: epoch) }
                    } else {
                        try write { try $0.removeUnseen(root: root, subtree: subtree, epoch: epoch,
                                                       preserving: complete ? [] : repairPaths) }
                    }
                }
                repairPaths = Set(Self.coalescedIndexPaths(repairPaths))
                // Known caches discovered by this scan are already excluded from
                // its results. Persist the resulting rules, not the pre-scan list.
                let fingerprint = !canCheckpoint || auto.isEmpty ? initialFingerprint : try? Self.recoveryConfiguration(
                    options: config, restored: restored, exclusions: Array(Set(automatic + auto.map(\.path))))
                let publishedCheckpoint: Bool
                #if KEYLANE_FILE_EVENT_TESTING
                checkpointBarrier?(eventID)
                #endif
                if canCheckpoint, let historyDomain, let lifetime, !token.cancelled, !lifetime.cancelled, let fingerprint {
                    publishedCheckpoint = try write { try $0.completeRecoveryScan(recoveryScan,
                        point: .init(eventID: eventID, configuration: fingerprint, retryPaths: repairPaths, historyDomain: historyDomain),
                        whileCurrent: { !token.cancelled && !lifetime.cancelled }) }
                } else { publishedCheckpoint = false }
                #if KEYLANE_FILE_EVENT_TESTING
                checkpointResult?(eventID, publishedCheckpoint)
                #endif
                // No queued live patch may retire a newly published point, or
                // reinsert an excluded row after the final reconciliation.
                try write { _ in session.nativePatchSealed = true }
                if !nativeScans.isEmpty, let lifetime, !lifetime.cancelled, !token.cancelled,
                   let nativeFingerprint = try? Self.nativeRecoveryConfiguration(options: config, restored: restored,
                       exclusions: Array(Set(automatic + auto.map(\.path)))) {
                    let eligibleNow = FileIndexVolumeHistory.eligibleRoots(config.roots, skippedLibrary: homeLibrary)
                    for (seed, scan) in nativeScans {
                        let root = seed.volume.identity.path
                        guard eligibleNow[root] == seed.volume else { continue }
                        var newlyExcluded: Set<String> = []
                        if let prior = seed.prior {
                            guard let additions = FileSearchIndex.volumeExclusionsToReconcile(
                                from: prior.point.configuration, to: nativeFingerprint, root: root) else { continue }
                            newlyExcluded = additions
                        }
                        let retries = Set(repairPaths.filter { path in
                            Self.ownsScanPath(path, root: root, homeLibrary: homeLibrary)
                                && !newlyExcluded.contains { FileSearchLocation.contains(path, in: $0) }
                        })
                        let point = FileIndexVolumeHistory.Checkpoint(identity: seed.volume.identity,
                                                                      configuration: nativeFingerprint, eventID: seed.eventID,
                                                                      anchors: seed.anchors)
                        _ = try write { try $0.completeVolumeRecovery(scan, record: .init(point: point, retryPaths: retries),
                            reconciledExclusions: newlyExcluded,
                            whileCurrent: { !token.cancelled && !lifetime.cancelled && seed.volume.isCurrent() }) }
                    }
                }
                let completedRepairs = repairPaths
                #if KEYLANE_FILE_EVENT_TESTING
                let completedRuleReads = ruleReads
                #endif
                scanSucceeded = true
                var stats = try write { try $0.stats() }; stats.invalid = invalid; stats.seconds = Date().timeIntervalSince(start)
                DispatchQueue.main.async {
                    guard self.cancellation === token, !token.cancelled else { return }
                    self.checkpointReady = publishedCheckpoint
                    self.liveBaselineReady = true
                    if startupVolumes != nil || self.waitingForVolumeRepairs {
                        self.waitingForVolumeRepairs = !completedRepairs.isEmpty
                        self.reconcilingUnprovedStartup = self.waitingForVolumeRepairs
                    } else if paths == nil { self.reconcilingUnprovedStartup = false }
                    self.checkpointLegacyConfiguration = nil
                    self.pendingRepairPaths = completedRepairs
                    self.checkpointConfiguration = self.checkpointReady ? fingerprint : nil
                    self.scanSession = nil
                    #if KEYLANE_FILE_EVENT_TESTING
                    self.testLastScanRuleReads = completedRuleReads
                    self.testScanCompleted?(paths == nil, processed)
                    #endif
                    // The database is authoritative and refreshes stats on open.
                    // A per-scan preference write can trigger another watched event.
                    self.indexing = false; self.stats = stats; self.inaccessible = denied
                    var known = Set(self.automaticExclusions.map(\.path))
                    let additions = auto.filter { known.insert($0.path).inserted }
                    if !additions.isEmpty {
                        self.automaticExclusions.append(contentsOf: additions)
                        self.saveAutomatic()
                    }
                    self.indexStatus = denied.isEmpty ? "索引已更新" : "部分目录无法访问，请重新授权搜索范围。"
                    self.refreshIndexedResults()
                    self.scheduleRefresh()
                    self.saveIdleRecoveryPoint()
                    // Newly staged work must wake a queue waiting on an older
                    // file's retry deadline. Hard database failures retain their
                    // independent backoff through contentRetryAfter.
                    self.pendingContentDrain?.cancel()
                    self.pendingContentDrain = nil
                    self.drainContent()
                }
            } catch { DispatchQueue.main.async {
                guard self.cancellation === token, !token.cancelled else { return }
                self.reportIndexFailure(error)
                self.scheduleRefresh()
            } }
        }
    }
    private struct LiveMetadataMutation {
        let path: String
        let root: String
        let record: FileIndexRecord?
        let proof: FileContentReader.Proof?
        let wakeFromEvent: Bool
    }

    // A slow baseline must not hold the writer or prevent ordinary file events
    // from becoming searchable. Reconcile with its epoch before baseline cleanup.
    private func patchLiveMetadata(_ paths: Set<String>, recursive: Set<String>) {
        guard !paths.isEmpty, indexing, let session = scanSession, Self.indexOptions(session.options) == Self.indexOptions(authorizedOptions),
              !session.token.cancelled else { return }
        session.enqueue(paths, recursive: recursive)
        let config = authorizedOptions, restored = restored, contentRoots = contentAuthorizedRoots
        let exclusions = config.excludedPaths + automaticExclusions.map(\.path)
        #if KEYLANE_FILE_EVENT_TESTING
        let clock = testLiveBatchClock ?? { ProcessInfo.processInfo.systemUptime }
        let didDecideLivePatch = testDidDecideLivePatch
        #else
        let clock = { ProcessInfo.processInfo.systemUptime }
        #endif
        patchWork.submit(cancelActive: false) { [weak self] _ in
            guard let self, !session.token.cancelled else { return }
            let request = session.takePaths()
            let certification = FileContentReader.Session()
            var pending = request.paths.sorted()
            var recursive = request.recursive
            var enqueued = Set(pending)
            var position = 0
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey,
                                           .volumeURLKey, .volumeIsLocalKey, .volumeIsRemovableKey, .volumeIsInternalKey]
            var locations = FileSearchLocation(options: config, automaticExclusions: exclusions, restored: restored)
            // Keep the first mutation immediately visible to the reader.
            // Later rows share bounded WAL commits. All filesystem work and
            // proof preparation remains outside the serial writer transaction.
            var batch: [LiveMetadataMutation] = []
            var sentFirst = false
            var batchStarted = clock()
            func flush() {
                guard !batch.isEmpty, !session.token.cancelled else { return }
                let staged = batch
                batch.removeAll(keepingCapacity: true)
                batchStarted = clock()
                do {
                    try self.writer.sync {
                        guard !session.token.cancelled, let db = self.writeDB else { throw CancellationError() }
                        guard !session.nativePatchSealed else { return }
                        var permits: [String: Bool] = [:]
                        func permitsPatch(_ root: String) throws -> Bool {
                            if let cached = permits[root] { return cached }
                            let allowed = try db.canApplyLiveVolumePatch(root: root, scan: session.nativeVolumeScans[root])
                            permits[root] = allowed
                            return allowed
                        }
                        func deletionOwners(_ path: String) -> [String] {
                            config.roots.filter { FileSearchLocation.contains(path, in: $0) || FileSearchLocation.contains($0, in: path) }
                        }
                        var remaining = max(0, Self.maxQueuedEvents - session.updated.count - session.removed.count)
                        let accepted = try staged.filter { change in
                            if session.protectsVolumeRecovery {
                                if change.record != nil {
                                    guard try permitsPatch(change.root) else { return false }
                                    if config.roots.count > 1, let priorOwner = try db.indexedOwner(of: change.path),
                                       priorOwner != change.root, try !permitsPatch(priorOwner) { return false }
                                } else {
                                    for root in deletionOwners(change.path) where try !permitsPatch(root) { return false }
                                }
                            }
                            if session.updated.contains(change.path) || session.removed.contains(change.path) { return true }
                            guard remaining > 0 else { return false }
                            remaining -= 1
                            return true
                        }
                        #if KEYLANE_FILE_EVENT_TESTING
                        didDecideLivePatch?(staged.map(\.path), Set(accepted.map(\.path)))
                        #endif
                        guard !accepted.isEmpty else { return }
                        if session.usesTransientSeen {
                            guard !session.transientSeenFinished else { return }
                            try db.prepareTransientSeen(epoch: session.epoch)
                        }
                        let deletionEpoch = UUID().uuidString
                        try db.transaction {
                            for change in accepted {
                                guard !session.token.cancelled else { throw CancellationError() }
                                if let record = change.record {
                                    try db.stagePreparedMetadata(record, root: change.root, epoch: session.epoch,
                                                                 contentSearch: config.contentSearch,
                                                                 revalidateUnchangedBody: session.revalidatesBodies || change.wakeFromEvent,
                                                                 wakeFromEvent: change.wakeFromEvent,
                                                                 proof: change.proof, isCancelled: { session.token.cancelled })
                                } else {
                                    for owner in deletionOwners(change.path) {
                                        try db.removeUnseen(root: owner, subtree: change.path, epoch: deletionEpoch)
                                    }
                                }
                            }
                            guard !session.token.cancelled else { throw CancellationError() }
                        }
                        // Only committed rows may suppress the baseline's stale
                        // enumeration. On rollback keep every dirty target.
                        for change in accepted {
                            if change.record != nil {
                                session.updated.insert(change.path); session.removed.remove(change.path)
                            } else {
                                session.updated.remove(change.path); session.removed.insert(change.path)
                            }
                        }
                    }
                } catch { /* Ordinary reconciliation still owns the dirty targets. */ }
            }
            while position < pending.count {
                if clock() - batchStarted >= 0.020 { flush() }
                let path = pending[position]; position += 1
                guard !session.token.cancelled else { return }
                guard !config.roots.contains(path),
                      let root = config.roots.filter({ FileSearchLocation.contains(path, in: $0) }).max(by: { $0.count < $1.count })
                else { continue }
                let url = URL(fileURLWithPath: path, isDirectory: false)
                // Match traversal: do not follow a user symlink directory.
                var parent = url.deletingLastPathComponent(), safe = true
                while parent.path != root {
                    guard FileSearchLocation.contains(parent.path, in: root),
                          let value = try? parent.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                          value.isDirectory == true, value.isSymbolicLink != true else { safe = false; break }
                    parent.deleteLastPathComponent()
                }
                guard safe else { continue }
                let record: FileIndexRecord?
                do {
                    let value = try url.resourceValues(forKeys: keys)
                    let directory = value.isDirectory == true
                    let external = value.volumeIsLocal == false || value.volumeIsRemovable == true || value.volumeIsInternal == false
                    if locations.includesIndexChange(at: path, directory: directory), config.externalVolumes || !external {
                        record = .init(path: path, name: url.lastPathComponent, volume: value.volume?.path ?? "/",
                                       modified: value.contentModificationDate?.timeIntervalSince1970 ?? 0,
                                       directory: directory, symlink: value.isSymbolicLink == true, external: external)
                    } else { record = nil }
                } catch {
                    // Missing targets are removals. Permission/transient failures
                    // retain saved records and are retried by normal reconciliation.
                    guard Self.isMissing(error), (try? FileManager.default.attributesOfItem(atPath: path)) == nil else { continue }
                    record = nil
                }
                if config.enforceDiskSpace,
                   self.availableCapacity(self.databaseURL.deletingLastPathComponent()) <= 128 * 1024 * 1024 + 102_400 { continue }
                do {
                    var proof: FileContentReader.Proof?
                    if let record, config.contentSearch, contentRoots.contains(root),
                       !record.directory, !record.symlink, FileContentReader.supports(record.path) {
                        let revalidate = session.revalidatesBodies || request.paths.contains(path)
                        let (needs, candidate) = try self.writer.sync { () -> (Bool, FileContentReader.Proof?) in
                            guard !session.token.cancelled, let db = self.writeDB else { throw CancellationError() }
                            let needs = try db.needsContentProof(record, root: root, contentSearch: config.contentSearch,
                                                                 force: revalidate)
                            return (needs, needs && revalidate ? try db.verifiedBodyProof(path: record.path, root: root) : nil)
                        }
                        if needs {
                            proof = certification.certify(path: record.path, owner: root, modified: record.modified,
                                                          reuseCandidate: candidate, externalVolumes: config.externalVolumes,
                                                          cancelled: { session.token.cancelled })
                        }
                    }
                    batch.append(.init(path: path, root: root, record: record, proof: proof,
                                       wakeFromEvent: request.paths.contains(path)))
                    if !sentFirst || batch.count == 32 {
                        flush()
                        sentFirst = true
                    }
                } catch { continue }
                if recursive.contains(path), let record, record.directory, !record.symlink, url.pathExtension.lowercased() != "app" {
                    var flags: FileManager.DirectoryEnumerationOptions = [.skipsSubdirectoryDescendants]
                    if !config.includeHidden { flags.insert(.skipsHiddenFiles) }
                    if let children = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: flags) {
                        while enqueued.count < 8192, let child = children.nextObject() as? URL {
                            if enqueued.insert(child.path).inserted { pending.append(child.path); recursive.insert(child.path) }
                        }
                    }
                }
            }
            flush()
            DispatchQueue.main.async {
                guard self.scanSession === session, !session.token.cancelled else { return }
                if self.hasQuery, !self.queryIsBlank, FileSearchLocation.typedURL(self.currentQuery) == nil { self.refreshIndexedResults() }
                self.pendingContentDrain?.cancel(); self.pendingContentDrain = nil
                self.drainContent()
            }
        }
    }

    private func reportIndexFailure(_ error: Error) {
        indexing = false
        liveBaselineReady = false
        let message = error.localizedDescription
        indexFailure = message
        indexStatus = message
        if localQueryResolved { publish() }
    }

    private static func directoryAccessDenied(_ path: String) -> Bool {
        guard Darwin.access(path, R_OK | X_OK) != 0 else { return false }
        return errno == EACCES || errno == EPERM
    }

    private static func isMissing(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code)
    }

    private static func hasAncestor(_ path: String, in candidates: Set<String>) -> Bool {
        guard !candidates.isEmpty else { return false }
        var ancestor = path[...]
        while true {
            if candidates.contains(String(ancestor)) { return true }
            guard ancestor != "/", let slash = ancestor.lastIndex(of: "/") else { return false }
            ancestor = slash == ancestor.startIndex ? ancestor[...slash] : ancestor[..<slash]
        }
    }

    private static func coalescedIndexPaths(_ paths: Set<String>, recursive: Set<String>? = nil) -> [String] {
        // Sorting by the directory prefix keeps every subtree next to its parent.
        let sorted = paths.map { ($0, $0 == "/" ? "/" : $0 + "/") }.sorted { $0.1 < $1.1 }
        var targets: [String] = []
        var parent = ""
        for (path, prefix) in sorted where parent.isEmpty || !prefix.hasPrefix(parent) {
            targets.append(path)
            parent = recursive?.contains(path) == false ? "" : prefix
        }
        return targets
    }

    private struct IndexEventBatch {
        let paths: CFArray
        let flags: [FSEventStreamEventFlags]
        let date: Date
        let eventID: FSEventStreamEventId
        let historical: Bool
    }

    private struct IndexEventConfiguration: Equatable {
        let options: FileSearchOptions
        let restored: Set<String>
        let exclusions: [AutomaticFileExclusion]
    }

    private struct IndexEventResult {
        var exclusions: [AutomaticFileExclusion]
        var churn: [String: (Date, Int)]
        var paths = Set<String>()
        var recursivePaths = Set<String>()
        var repairWakePaths = Set<String>()
        var permissionWakeDirectories = Set<String>()
        var urgentPaths = Set<String>()
        var requiresFullScan = false
    }

    private final class WatchContext {
        weak var owner: FileSearchController?
        let lifetime: FileScanCancellation
        init(owner: FileSearchController, lifetime: FileScanCancellation) {
            self.owner = owner; self.lifetime = lifetime
        }
    }

    private static let globalDiscontinuity = FSEventStreamEventFlags(kFSEventStreamEventFlagUserDropped
        | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped)
    private static let scopeIdentityEvents = FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged
        | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount)

    private var eventConfiguration: IndexEventConfiguration {
        .init(options: Self.indexOptions(authorizedOptions), restored: restored, exclusions: automaticExclusions)
    }

    private func stopWatch(insideCallback: Bool = false) {
        watchLifetime?.cancel()
        watchLifetime = nil
        liveBaselineReady = false
        acceptedEventID = 0
        pendingEvents.removeAll()
        pendingEventCount = 0
        processingEvents = false
        eventInbox.cancel()
        eventInbox = FileScanCancellation()
        localBacklogPending = false
        replayingEvents = false
        pendingRefresh?.cancel()
        pendingRefresh = nil
        pendingRefreshDeferred = false
        urgentRefresh = false
        nextIdleCheckpointUptime = 0
        dirtyPaths.removeAll(); dirtyRecursivePaths.removeAll()
        if let old = watch {
            watch = nil
            let close = {
                FSEventStreamStop(old)
                FSEventStreamInvalidate(old)
                FSEventStreamRelease(old)
            }
            if insideCallback { DispatchQueue.main.async(execute: close) } else { close() }
        }
    }

    private func currentIndexEventID() -> FSEventStreamEventId {
        #if KEYLANE_FILE_EVENT_TESTING
        if let testQuietIndexEventID { return testQuietIndexEventID }
        #endif
        return FSEventsGetCurrentEventId()
    }

    private func freshIndexEventID() -> FSEventStreamEventId {
        let id = currentIndexEventID()
        guard id > 0, id < FSEventStreamEventId(kFSEventStreamEventIdSinceNow) else { return 0 }
        if let upper = wrapUpperBound {
            // Do not mistake a still-cached pre-wrap system sample for a new
            // position. An unproven fresh watcher is live-only.
            guard id < upper else { return 0 }
            wrapUpperBound = nil
        }
        return id
    }

    /// Capacity is an application-side failure, not evidence the OS stream
    /// lost continuity. The exact affected paths are no longer provable, so
    /// invalidate the cursor and fully reconcile the existing approved roots
    /// while keeping the healthy stream subscribed.
    private func reconcileAfterLocalBacklog(_ lifetime: FileScanCancellation) {
        guard watchLifetime === lifetime, !lifetime.cancelled else { return }
        eventInbox.cancel()
        eventInbox = FileScanCancellation()
        pendingEvents.removeAll()
        pendingEventCount = 0
        processingEvents = false
        // This baseline has not started yet. It covers any additionally
        // discarded events that occurred before its filesystem snapshot.
        guard !localBacklogPending else { return }
        localBacklogPending = true
        acceptedEventID = 0
        liveBaselineReady = false
        checkpointReady = false
        checkpointConfiguration = nil
        checkpointLegacyConfiguration = nil
        nextIdleCheckpointUptime = 0
        pendingRefresh?.cancel()
        pendingRefresh = nil
        pendingRefreshDeferred = false
        urgentRefresh = false
        dirtyPaths.removeAll(); dirtyRecursivePaths.removeAll()
        cancellation.cancel()
        scanWork.cancel(); patchWork.cancel(); scanSession = nil
        let recovery = FileScanCancellation()
        cancellation = recovery
        indexing = false
        restoringIndex = true
        writer.async { [weak self] in
            guard let self, !recovery.cancelled, !lifetime.cancelled else { return }
            do { try self.writeDB?.invalidateRecoveryPoint() }
            catch {
                DispatchQueue.main.async {
                    guard self.cancellation === recovery, !recovery.cancelled else { return }
                    self.reportIndexFailure(error)
                }
            }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.watchLifetime === lifetime, !lifetime.cancelled else { return }
            self.localBacklogPending = false
            if self.cancellation === recovery, !recovery.cancelled {
                self.restoringIndex = false
                self.startIndex(reason: "local-event-backlog")
            }
            self.processPendingEvents()
        }
    }

    private func restartAfterDiscontinuity(_ lifetime: FileScanCancellation, wrapped: Bool) {
        guard watchLifetime === lifetime else { return }
        if wrapped, acceptedEventID > 0 {
            wrapUpperBound = min(wrapUpperBound ?? UInt64.max, acceptedEventID)
        } else if wrapped, wrapUpperBound == nil {
            wrapUpperBound = 1 // No trusted earlier position from which to prove a lower sample.
        }
        stopWatch(insideCallback: true)
        cancellation.cancel()
        scanWork.cancel(); patchWork.cancel(); scanSession = nil
        let restart = FileScanCancellation()
        cancellation = restart
        checkpointReady = false
        checkpointConfiguration = nil
        checkpointLegacyConfiguration = nil
        pendingRepairPaths.removeAll()
        churn.removeAll()
        indexing = false
        restoringIndex = true
        // Serial after any already-running writer and before the replacement
        // baseline. Old scan/idle work is also fenced at its write boundary.
        writer.async { [weak self] in
            do { try self?.writeDB?.invalidateRecoveryPoint() }
            catch {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.cancellation === restart else { return }
                    self.reportIndexFailure(error)
                }
            }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.cancellation === restart, !restart.cancelled else { return }
            self.restoringIndex = false
            self.startIndex()
        }
    }

    private func startWatch(since eventID: FSEventStreamEventId = FSEventStreamEventId(kFSEventStreamEventIdSinceNow)) {
        let roots = authorizedRoots
        guard watchLifetime == nil, watchEnabled, options.enabled, !indexPaused, !roots.isEmpty else { return }
        let lifetime = FileScanCancellation()
        #if KEYLANE_FILE_EVENT_TESTING
        if testQuietIndexEventID != nil {
            testQuietWatchStart = eventID
            watchLifetime = lifetime
            replayingEvents = false
            return
        }
        #endif
        let owner = WatchContext(owner: self, lifetime: lifetime)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(owner).toOpaque(),
            retain: { pointer in
                guard let pointer else { return nil }
                _ = Unmanaged<WatchContext>.fromOpaque(pointer).retain()
                return pointer
            }, release: { pointer in
                if let pointer { Unmanaged<WatchContext>.fromOpaque(pointer).release() }
            }, copyDescription: nil)
        watch = withExtendedLifetime(owner) {
            FSEventStreamCreate(nil, { _, context, count, rawPaths, flags, ids in
                guard let context, count > 0 else { return }
                let callback = Unmanaged<WatchContext>.fromOpaque(context).takeUnretainedValue()
                let paths = Unmanaged<CFArray>.fromOpaque(rawPaths).takeUnretainedValue()
                let flags = UnsafeBufferPointer(start: flags, count: count)
                let positions = UnsafeBufferPointer(start: ids, count: count)
                let last = zip(positions, flags).reduce(FSEventStreamEventId(0)) { maximum, event in
                    let (id, flag) = event
                    return flag & FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone) == 0
                        && id < FSEventStreamEventId(kFSEventStreamEventIdSinceNow) ? max(maximum, id) : maximum
                }
                #if KEYLANE_FILE_EVENT_TESTING
                if let trace = callback.owner?.testTraceRawIndexPath {
                    let current = callback.owner?.watchLifetime === callback.lifetime
                    for (path, flag) in zip(paths as! [String], flags) { trace(path, flag, current) }
                }
                #endif
                callback.owner?.acceptIndexEvents(paths: paths, flags: flags, eventID: last, from: callback.lifetime)
            }, &context, roots as CFArray, eventID, 2,
               FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot))
        }
        if let watch {
            FSEventStreamSetDispatchQueue(watch, .main)
            if FSEventStreamStart(watch) {
                watchLifetime = lifetime
                replayingEvents = eventID != FSEventStreamEventId(kFSEventStreamEventIdSinceNow)
            } else {
                FSEventStreamInvalidate(watch)
                FSEventStreamRelease(watch)
                self.watch = nil
            }
        }
    }

    private func acceptIndexEvents(paths: CFArray, flags: UnsafeBufferPointer<FSEventStreamEventFlags>,
                                   eventID: FSEventStreamEventId, from lifetime: FileScanCancellation) {
        guard watchLifetime === lifetime, !lifetime.cancelled, !flags.isEmpty else { return }
        let wrapped = flags.contains { $0 & FSEventStreamEventFlags(kFSEventStreamEventFlagEventIdsWrapped) != 0 }
        let scopes = authorizedRoots
        let discontinuity = zip(paths as! [String], flags).contains { path, flag in
            if flag & Self.globalDiscontinuity != 0 { return true }
            if flag & Self.scopeIdentityEvents != 0 {
                return scopes.contains { FileSearchLocation.contains($0, in: path) || FileSearchLocation.contains(path, in: $0) }
            }
            if flag & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs) != 0 {
                return scopes.contains { FileSearchLocation.contains($0, in: path) }
                    && !scopes.contains { FileSearchLocation.contains(path, in: $0) }
            }
            return false
        }
        if discontinuity {
            restartAfterDiscontinuity(lifetime, wrapped: wrapped)
            return
        }
        if flags.count > Self.maxQueuedEvents - pendingEventCount {
            if flags.contains(where: { $0 & FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone) != 0 }) { replayingEvents = false }
            reconcileAfterLocalBacklog(lifetime)
            return
        }
        // The numeric position is meaningful only in its own active generation.
        let floor = wrapUpperBound.map { eventID < $0 ? eventID : 0 } ?? eventID
        pendingEvents.append(.init(paths: paths, flags: Array(flags), date: Date(), eventID: floor, historical: replayingEvents))
        if flags.contains(where: { $0 & FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone) != 0 }) { replayingEvents = false }
        pendingEventCount += flags.count
        processPendingEvents()
    }

    #if KEYLANE_FILE_EVENT_TESTING
    // Feed loss/wrap flags deterministically through the production event pipeline.
    var testScanCompleted: ((Bool, Int) -> Void)?
    var testDisableVolumeRecovery = false
    var testStartupReplayPageSize = 8_192
    var testRoutineLibraryPath: String?
    var testRefreshIsDeferred: Bool { pendingRefreshDeferred }
    private(set) var testLastScanRuleReads = 0
    var testDidBeginIndexRestoration: (() -> Void)?
    var testQuietIndexEventID: FSEventStreamEventId?
    var testDurableHistoryDomain: UUID?
    private(set) var testQuietWatchStart: FSEventStreamEventId?
    private(set) var testFullIndexScans = 0
    var testScanStartBarrier: (() -> Void)?
    var testCheckpointBarrier: ((FSEventStreamEventId) -> Void)?
    var testCheckpointResult: ((FSEventStreamEventId, Bool) -> Void)?

    // A returned emitter retains a generation even after its watcher retires.
    func testEventEmitter() -> (([String], [FSEventStreamEventFlags], FSEventStreamEventId) -> Void)? {
        guard let lifetime = watchLifetime else { return nil }
        return { [weak self] paths, flags, eventID in
            precondition(paths.count == flags.count)
            flags.withUnsafeBufferPointer {
                self?.acceptIndexEvents(paths: paths as CFArray, flags: $0, eventID: eventID, from: lifetime)
            }
        }
    }

    var testWriterTransactions: UInt64 { writer.sync { writeDB?.writeDiagnostics.transactions ?? 0 } }
    var testWriterMetadataAndSeenWrites: (UInt64, UInt64) {
        writer.sync { (writeDB?.writeDiagnostics.metadataWrites ?? 0, writeDB?.writeDiagnostics.seenWrites ?? 0) }
    }
    var testWatchIdentity: ObjectIdentifier? { watchLifetime.map(ObjectIdentifier.init) }
    var testLiveBatchClock: (() -> Double)?
    var testDidDecideLivePatch: (([String], Set<String>) -> Void)?
    var testBeforeClassifyingEvents: (() -> Void)?
    var testPendingRepairPaths: Set<String> { pendingRepairPaths }
    var testBeforeShortContentSearch: (() -> Void)?
    var testBeforeLocalQuery: ((String) -> Void)?
    var testBeforeScanDirectory: ((String) -> Void)?
    var testBeforeEnumeratingDirectory: ((String) -> Void)?
    var testBeforeContentBatchCommit: (([FileSearchIndex.ContentUpdate]) -> Void)?
    var testAfterPermissionWake: (() -> Void)?
    var testBeforeCommitMetadata: ((String) -> Void)?
    var testEventsIdle: Bool { !processingEvents && pendingEvents.isEmpty && pendingRefresh == nil && !indexing }
    var testQueryDiagnostics: LatestWorkQueue.Diagnostics { queryWork.diagnostics }
    func testRefreshQuery() { refreshIndexedResults() }
    var testHasNativeFileWatcher: Bool { watch != nil && watchLifetime != nil }
    var testEventPipelineIdle: Bool {
        !indexing && !processingEvents && !localBacklogPending && pendingEvents.isEmpty && pendingRefresh == nil && dirtyPaths.isEmpty
    }
    var testTraceRawIndexPath: ((String, FSEventStreamEventFlags, Bool) -> Void)?
    var testTraceEligibleIndexPath: ((String) -> Void)?
    func testIndexEvents(paths: [String], flags: [FSEventStreamEventFlags]) {
        testEventEmitter()?(paths, flags, currentIndexEventID())
    }
    #endif

    private var churn: [String: (Date, Int)] = [:]

    private func wakePermissionContent(in directories: Set<String>, watcher: FileScanCancellation) {
        guard !directories.isEmpty, options.contentSearch, !indexPaused else { return }
        let token = contentLifetime
        let roots = contentAuthorizedRoots
        let config = eventConfiguration
        #if KEYLANE_FILE_EVENT_TESTING
        let afterWake = testAfterPermissionWake
        #endif
        // Access checks run off the writer and metadata scans. The content
        // worker rechecks the exact owner, ignore policy, file proof and token
        // before reading, even if permissions change again before the retry.
        eventQueue.async { [weak self] in
            guard let self, !token.cancelled, !watcher.cancelled else { return }
            var location = FileSearchLocation(options: config.options, automaticExclusions: config.exclusions.map(\.path),
                                              restored: config.restored)
            let allowed = directories.filter { path in
                !token.cancelled && !watcher.cancelled && Darwin.access(path, R_OK | X_OK) == 0
                    && (roots.contains(path) || location.includesIndexChange(at: path, directory: true))
            }
            guard !allowed.isEmpty else { return }
            let homeLibrary = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library").path
            self.writer.async {
                guard !token.cancelled, !watcher.cancelled, let db = self.writeDB else { return }
                do {
                    if let batch = self.activeContentBatch, batch.token === token {
                        for job in batch.jobs where roots.contains(job.root) {
                            if allowed.contains(where: { directory in
                                directory != job.path
                                    && Self.ownsScanPath(directory, root: job.root, homeLibrary: homeLibrary)
                                    && FileSearchLocation.contains(job.path, in: directory)
                            }) {
                                batch.permissionRecovery[job.path] = watcher
                            }
                        }
                    }
                    var woke = false
                    for path in allowed {
                        for root in roots where Self.ownsScanPath(path, root: root, homeLibrary: homeLibrary) {
                            if try db.wakePermissionContent(under: path, ownedBy: root) { woke = true }
                        }
                    }
                    #if KEYLANE_FILE_EVENT_TESTING
                    afterWake?()
                    #endif
                    if woke {
                        DispatchQueue.main.async {
                            guard !token.cancelled, !watcher.cancelled else { return }
                            self.pendingContentDrain?.cancel()
                            self.pendingContentDrain = nil
                            self.drainContent()
                        }
                    }
                } catch {
                    DispatchQueue.main.async { if !token.cancelled { self.reportContentFailure(error) } }
                }
            }
        }
    }

    private func processPendingEvents() {
        guard let lifetime = watchLifetime, !processingEvents, !localBacklogPending else { return }
        guard !pendingEvents.isEmpty else { return }
        let inbox = eventInbox
        let batches = pendingEvents
        let count = pendingEventCount
        let config = eventConfiguration
        let churn = churn
        pendingEvents = []
        pendingEventCount = 0
        processingEvents = true
        #if KEYLANE_FILE_EVENT_TESTING
        let beforeClassifying = testBeforeClassifyingEvents
        #endif
        eventQueue.async { [weak self] in
            #if KEYLANE_FILE_EVENT_TESTING
            beforeClassifying?()
            #endif
            guard let result = Self.classifyEvents(batches, configuration: config, churn: churn, lifetime: inbox) else { return }
            DispatchQueue.main.async {
                guard let self, self.watchLifetime === lifetime, self.eventInbox === inbox,
                      !lifetime.cancelled, !inbox.cancelled else { return }
                self.processingEvents = false
                if config == self.eventConfiguration {
                    if self.durableHistoryDomain != nil {
                        self.acceptedEventID = max(self.acceptedEventID, batches.map(\.eventID).max() ?? 0)
                    }
                    self.churn = result.churn
                    if self.automaticExclusions != result.exclusions {
                        let changedPaths = self.automaticExclusions.map(\.path) != result.exclusions.map(\.path)
                        self.automaticExclusions = result.exclusions
                        // Skip counters are session diagnostics. Persist actual
                        // exclusions, not a preference write for each ignored event.
                        if changedPaths { self.saveAutomatic() }
                    }
                    if result.requiresFullScan {
                        self.restartAfterDiscontinuity(lifetime, wrapped: false)
                        return
                    }
                    var paths = result.paths
                    self.wakePermissionContent(in: result.permissionWakeDirectories.intersection(paths), watcher: lifetime)
                    var recursive = result.recursivePaths.intersection(paths)
                    // A normal directory modification (e.g. adding a sibling)
                    // cannot make a different inaccessible subtree readable.
                    // Retry exact repair targets and ancestors with recovery flags.
                    if !result.repairWakePaths.isEmpty || !self.pendingRepairPaths.isDisjoint(with: paths) {
                        let repairTriggers = result.repairWakePaths.intersection(paths)
                        for repair in self.pendingRepairPaths {
                            if paths.contains(repair) || Self.hasAncestor(repair, in: repairTriggers) {
                                paths.insert(repair); recursive.insert(repair)
                                self.urgentRefresh = true
                            }
                        }
                    }
                    for root in self.authorizedRoots where !recursive.contains(root) {
                        paths.remove(root) // Root metadata itself is not a searchable row.
                    }
                    self.dirtyPaths.formUnion(paths)
                    self.dirtyRecursivePaths.formUnion(recursive)
                    self.urgentRefresh = self.urgentRefresh || !result.urgentPaths.isDisjoint(with: paths)
                    #if KEYLANE_FILE_EVENT_TESTING
                    if let trace = self.testTraceEligibleIndexPath { paths.forEach(trace) }
                    #endif
                    if self.dirtyPaths.count > Self.maxQueuedEvents {
                        self.reconcileAfterLocalBacklog(lifetime)
                        return
                    }
                    if batches.contains(where: { $0.flags.contains { $0 & FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone) != 0 } }), !self.indexing { self.indexStatus = "索引已恢复" }
                    self.patchLiveMetadata(paths, recursive: recursive)
                    self.scheduleRefresh()
                } else {
                    // An exclusion, grant, or restore changed while filtering.
                    // Replay the batch in order using the new rules.
                    if count <= Self.maxQueuedEvents - self.pendingEventCount {
                        self.pendingEvents = batches + self.pendingEvents
                        self.pendingEventCount += count
                    } else {
                        self.reconcileAfterLocalBacklog(lifetime)
                        return
                    }
                }
                self.processPendingEvents()
                self.saveIdleRecoveryPoint()
            }
        }
    }

    // Filtered events can advance the cursor only while the saved baseline is
    // complete and no accepted work is outstanding. Queue ordering keeps this
    // write before any later scan invalidation.
    private func saveIdleRecoveryPoint() {
        guard checkpointReady, !indexing, !processingEvents, !localBacklogPending, pendingEvents.isEmpty,
              dirtyPaths.isEmpty,
              let lifetime = watchLifetime, let configuration = checkpointConfiguration, let historyDomain = durableHistoryDomain else { return }
        #if !KEYLANE_FILE_EVENT_TESTING
        // Filtered traffic also advances the cursor, but an idle cursor
        // update must not continuously write in response to filesystem noise.
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= nextIdleCheckpointUptime else { return }
        nextIdleCheckpointUptime = now + 30
        #endif
        let config = eventConfiguration
        let legacy = checkpointLegacyConfiguration
        let eventID = acceptedEventID
        let token = cancellation
        let repairs = pendingRepairPaths
        writer.async { [weak self] in
            guard let self, !lifetime.cancelled, !token.cancelled, let db = self.writeDB else { return }
            do {
                guard try Self.recoveryConfiguration(options: config.options, restored: config.restored,
                                                    exclusions: config.exclusions.map(\.path)) == configuration else { return }
                let value = FileSearchIndex.RecoveryPoint(eventID: eventID, configuration: configuration, retryPaths: repairs, historyDomain: historyDomain)
                guard try db.advanceExistingRecoveryPoint(value, compatibleConfiguration: legacy,
                    whileCurrent: { !lifetime.cancelled && !token.cancelled }) else {
                    DispatchQueue.main.async {
                        if self.cancellation === token, !token.cancelled { self.checkpointReady = false }
                    }
                    return
                }
            } catch {
                DispatchQueue.main.async {
                    if !token.cancelled { self.checkpointReady = false; self.reportIndexFailure(error) }
                }
            }
        }
    }

    private static func classifyEvents(_ batches: [IndexEventBatch], configuration: IndexEventConfiguration,
                                       churn: [String: (Date, Int)], lifetime: FileScanCancellation) -> IndexEventResult? {
        let options = configuration.options
        var result = IndexEventResult(exclusions: configuration.exclusions, churn: churn)
        let ignores = FileSearchRules.pathFilter(options.ignorePatterns)
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library").path
        let globalRecovery = FSEventStreamEventFlags(kFSEventStreamEventFlagUserDropped
            | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped)
        let scopedRecovery = FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount)
        for batch in batches {
            guard !lifetime.cancelled else { return nil }
            let paths = batch.paths as! [String]
            let requiresFullScan = zip(paths, batch.flags).contains { path, flags in
                if flags & globalRecovery != 0 { return true }
                if flags & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs) != 0,
                   !options.roots.contains(where: { FileSearchLocation.contains(path, in: $0) }),
                   options.roots.contains(where: { FileSearchLocation.contains($0, in: path) }) { return true }
                return flags & scopedRecovery != 0 && options.roots.contains {
                    FileSearchLocation.contains(path, in: $0) || FileSearchLocation.contains($0, in: path)
                }
            }
            result.requiresFullScan = result.requiresFullScan || requiresFullScan
            result.churn = result.churn.filter { batch.date.timeIntervalSince($0.value.0) < 60 }
            var indexLocations: FileSearchLocation?
            var targets = Set<String>()
            var newExclusions = Set<String>()
            for (path, flags) in zip(paths, batch.flags) {
                if flags & FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone) != 0 { continue }
                if flags & Self.scopeIdentityEvents != 0 { continue }
                guard !lifetime.cancelled else { return nil }
                if let i = result.exclusions.firstIndex(where: { FileSearchLocation.contains(path, in: $0.path) }) {
                    result.exclusions[i].events += 1
                    continue
                }
                let target = options.useIgnoreFiles ? indexEventTarget(path) : path
                targets.insert(target)
                let recoveryFlags = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagItemChangeOwner)
                if target != path || flags & recoveryFlags != 0 { result.urgentPaths.insert(target) }
                let structuralChange = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated
                    | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
                    | kFSEventStreamEventFlagItemChangeOwner)
                let inodeChange = flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemInodeMetaMod) != 0
                let possibleDirectory = flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile) == 0
                let directoryPermission = FSEventStreamEventFlags(kFSEventStreamEventFlagItemInodeMetaMod | kFSEventStreamEventFlagItemChangeOwner)
                if target == path, flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir) != 0,
                   flags & directoryPermission != 0 {
                    result.permissionWakeDirectories.insert(path)
                }
                if possibleDirectory, inodeChange || flags & structuralChange != 0 {
                    // Inode notifications alone are common during cloud sync.
                    // They can wake saved repairs without expanding a healthy directory.
                    result.repairWakePaths.insert(target)
                }
                if target != path || flags & structuralChange != 0 {
                    result.recursivePaths.insert(target)
                } else if inodeChange, possibleDirectory, options.roots.contains(target), directoryAccessDenied(target) {
                    // Scope roots have no index row. Only revisit a root on an
                    // inode-only event if it is unreadable, so repair is recorded.
                    result.recursivePaths.insert(target)
                    result.urgentPaths.insert(target)
                }
                // Historical changes may span days; they are not a one-minute burst.
                guard !batch.historical, let directory = FileIndexExclusionPolicy.changeCandidate(
                    for: path, scopes: options.roots, restored: configuration.restored, includeHidden: options.includeHidden
                ) else { continue }
                if indexLocations == nil {
                    indexLocations = FileSearchLocation(options: options, automaticExclusions: [], restored: configuration.restored)
                }
                let isDirectory = flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir) != 0
                guard indexLocations?.includesIndexChange(at: path, directory: isDirectory) == true else { continue }
                let previous = result.churn[directory] ?? (batch.date, 0)
                if previous.1 + 1 >= 120 {
                    result.exclusions.append(.init(path: directory, reason: "一分钟内持续变化的构建或缓存目录", events: 0))
                    newExclusions.insert(directory)
                    result.churn.removeValue(forKey: directory)
                } else {
                    result.churn[directory] = (previous.0, previous.1 + 1)
                }
            }
            // Keep known targets for prompt live patches even when an additional
            // conservative baseline is required to recover unknown changes.
            for path in targets {
                guard !lifetime.cancelled else { return nil }
                guard options.roots.contains(where: { FileSearchLocation.contains(path, in: $0) }) else { continue }
                if !options.includeHidden && path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { continue }
                if FileSearchLocation.contains(path, in: library),
                   !options.roots.contains(where: { FileSearchLocation.contains($0, in: library) && FileSearchLocation.contains(path, in: $0) }) { continue }
                if result.exclusions.contains(where: { FileSearchLocation.contains(path, in: $0.path) })
                    || options.excludedPaths.contains(where: { FileSearchLocation.contains(path, in: $0) })
                    || ignores(path, URL(fileURLWithPath: path).lastPathComponent) { continue }
                result.paths.insert(path)
            }
            // Purge newly excluded subtrees even though their own events were filtered above.
            result.paths.formUnion(newExclusions)
            result.urgentPaths.formUnion(newExclusions)
        }
        return result
    }

    private static func indexEventTarget(_ path: String) -> String {
        let url = URL(fileURLWithPath: path)
        if [".gitignore", ".ignore", ".rayignore"].contains(url.lastPathComponent) {
            return url.deletingLastPathComponent().path
        }
        if path.hasSuffix("/.git/info/exclude") { return String(path.dropLast("/.git/info/exclude".count)) }
        return path
    }

    private func scheduleRefresh() {
        guard !indexPaused, !indexing, !restoringIndex, !dirtyPaths.isEmpty else { return }
        let scopes = authorizedRoots
        #if KEYLANE_FILE_EVENT_TESTING
        let library = testRoutineLibraryPath ?? userLibraryPath
        #else
        let library = userLibraryPath
        #endif
        let deferBatch = liveBaselineReady && !urgentRefresh && dirtyPaths.allSatisfy {
            FileIndexExclusionPolicy.isRoutineLibraryChange($0, scopes: scopes, library: library)
        }
        if let pendingRefresh {
            // Ordinary traffic never extends the deadline, while a real file
            // change or explicit recovery can pull the pending batch forward.
            guard pendingRefreshDeferred && !deferBatch else { return }
            pendingRefresh.cancel()
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingRefresh = nil
            self.pendingRefreshDeferred = false
            guard !self.indexing else { return }
            if !self.liveBaselineReady { self.startIndex(reason: "incomplete-checkpoint"); return }
            let paths = self.dirtyPaths
            let recursive = self.dirtyRecursivePaths
            self.dirtyPaths.removeAll(); self.dirtyRecursivePaths.removeAll()
            self.urgentRefresh = false
            if !paths.isEmpty { self.scanIndex(paths: paths, recursivePaths: recursive) }
        }
        pendingRefresh = work
        pendingRefreshDeferred = deferBatch
        DispatchQueue.main.asyncAfter(deadline: .now() + (deferBatch ? 30 : 2), execute: work)
    }
}

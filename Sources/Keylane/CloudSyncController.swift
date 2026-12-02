import AppKit
import Combine
import KeylaneCore

final class CloudSyncController: ObservableObject {
    @Published private(set) var enabled: Bool
    @Published private(set) var busy = false
    @Published private(set) var status = "尚未启用"
    @Published private(set) var lastSync: Date?
    @Published private(set) var devices: [SyncManifest] = []
    @Published private(set) var counts: [SyncCategory: Int] = [:]
    @Published private(set) var folderName: String
    @Published private(set) var categories: Set<SyncCategory>
    @Published var shortcutApproval: SyncedShortcutInbox.Candidate?
    @Published private(set) var pendingShortcuts: [SyncedShortcutInbox.Candidate] = []
    private var shortcutInboxCache: (inbox: Data?, active: Data?, content: Data?)?
    private let defaults: UserDefaults
    private let local: URL
    private let deviceID: UUID
    private let worker = DispatchQueue(label: "org.keylane.cloud-sync", qos: .utility)
    private var timer: Timer?
    private var queued: DispatchWorkItem?
    private var changes: NSObjectProtocol?
    private var contentChanges: NSObjectProtocol?
    private var changeSignal: DispatchSourceUserDataAdd?
    private var pendingChanges = false
    private var watcher: NSMetadataQuery?
    private var watcherFolder: URL?
    private var watcherReady = false
    private var watcherAccess = false
    private var watcherObservers: [NSObjectProtocol] = []
    private var generation = UUID()
    private var running = false
    private var started = false
    private weak var model: Model?

    init(model: Model?, defaults: UserDefaults = .standard, localDirectory: URL? = nil) {
        self.model = model; self.defaults = defaults
        deviceID = defaults.string(forKey: "sync.deviceID").flatMap(UUID.init(uuidString:)) ?? UUID()
        enabled = defaults.bool(forKey: "sync.enabled")
        categories = Set(SyncCategory.allCases.filter { defaults.object(forKey: "sync.category." + $0.rawValue) as? Bool ?? ($0 != .clipboard) })
        folderName = defaults.string(forKey: "sync.folderName") ?? "未选择"
        local = localDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Keylane/Sync", isDirectory: true)
    }
    func refreshShortcutInbox() {
        let marker = (inbox: defaults.data(forKey: SyncedShortcutInbox.storageKey), active: defaults.data(forKey: "shortcuts"), content: defaults.data(forKey: ShortcutContentTrust.storageKey))
        if let cached = shortcutInboxCache, cached.inbox == marker.inbox, cached.active == marker.active, cached.content == marker.content { return }
        shortcutInboxCache = marker
        do {
            let next = try SyncedShortcutInbox(defaults: defaults).pending()
            if pendingShortcuts != next { pendingShortcuts = next }
        }
        catch { pendingShortcuts = []; status = "无法读取本机快捷键待批准记录。" }
    }
    func shortcutTitle(_ candidate: SyncedShortcutInbox.Candidate) -> String {
        model?.launcherModules?.shortcutCommandGroups.flatMap(\.commands)
            .first { $0.declaration.id.rawValue == candidate.command }?.declaration.title ?? candidate.command
    }
    func shortcutPendingDetail(_ candidate: SyncedShortcutInbox.Candidate) -> String {
        let contentPaused = ShortcutContentTrust.tracks(candidate.command)
            && !ShortcutContentTrust(defaults: defaults).isApproved(candidate.command, binding: candidate.localBinding)
        let state = candidate.invalidReceipt != nil ? "收到无效更新，请先在本机快捷键设置中调整。" :
            (contentPaused ? "已保存键位保留；动态内容尚未认可，快捷键已暂停。" : "批准前保留本机现有绑定。")
        return ["命令：" + candidate.command,
                "已保存：" + (candidate.localBinding?.label ?? "未绑定") + "；候选：" + (candidate.shortcut?.label ?? "移除绑定"), state].joined(separator: "\n")
    }
    func reviewShortcut(_ candidate: SyncedShortcutInbox.Candidate) { shortcutApproval = candidate }
    func shortcutReviewText(_ candidate: SyncedShortcutInbox.Candidate) -> String {
        ["命令：" + candidate.command,
         "本机已保存：" + (candidate.localBinding?.label ?? "未绑定"),
         "将批准：" + (candidate.shortcut?.label ?? "移除本机绑定"),
         candidate.contentSummary ?? (ShortcutContentTrust.tracks(candidate.command) && candidate.shortcut != nil ? "内容不存在或暂不可用。" : ""),
         candidate.contentVersion.map { "内容版本：" + $0 } ?? "",
         "仅在这台 Mac 生效；候选或本机绑定变化后，此次确认失效。"].joined(separator: "\n")
    }
    func approveShortcut(_ expected: SyncedShortcutInbox.Candidate) {
        defer { shortcutApproval = nil; refreshShortcutInbox() }
        guard let model else { return }
        do {
            try model.approveSyncedShortcut(expected)
            status = expected.shortcut == nil ? "已批准移除此本机绑定。" : "已批准此命令的本机快捷键。"
        } catch { status = (error as? LocalizedError)?.errorDescription ?? "绑定或候选已改变，请重新核对后批准。" }
    }
    func start() {
        guard !started else { return }; started = true
        refreshShortcutInbox()
        let signal = DispatchSource.makeUserDataAddSource(queue: .main)
        signal.setEventHandler { [weak self] in self?.refreshShortcutInbox(); self?.schedule() }; signal.resume(); changeSignal = signal
        // Notifications originate on database queues. Merge them without synchronously waiting
        // on the UI or allocating one main-queue callback for each imported history row.
        changes = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: defaults, queue: nil) { _ in signal.add(data: 1) }
        contentChanges = NotificationCenter.default.addObserver(forName: .keylaneSyncSourceChanged, object: nil, queue: nil) { _ in signal.add(data: 1) }
        if enabled { defaults.set(deviceID.uuidString, forKey: "sync.deviceID"); startTimer(); schedule() }
    }
    func stop() {
        started = false; generation = UUID(); stopWatcher(); timer?.invalidate(); timer = nil; queued?.cancel()
        if let changes { NotificationCenter.default.removeObserver(changes) }; changes = nil
        if let contentChanges { NotificationCenter.default.removeObserver(contentChanges) }; contentChanges = nil
        changeSignal?.cancel(); changeSignal = nil; pendingChanges = false
    }
    func setEnabled(_ value: Bool) {
        if value && defaults.data(forKey: "sync.folderBookmark") == nil { chooseFolder(enableAfter: true); return }
        generation = UUID(); enabled = value; defaults.set(value, forKey: "sync.enabled")
        queued?.cancel(); timer?.invalidate(); timer = nil
        if value { defaults.set(deviceID.uuidString, forKey: "sync.deviceID"); startTimer(); schedule() } else { stopWatcher(); status = "已暂停，保留本机与 iCloud 数据" }
    }
    func setCategory(_ category: SyncCategory, enabled value: Bool) {
        if value { categories.insert(category) } else { categories.remove(category) }
        defaults.set(value, forKey: "sync.category." + category.rawValue)
        generation = UUID(); schedule()
    }
    func chooseFolder(enableAfter: Bool = false) {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.canCreateDirectories = true; panel.allowsMultipleSelection = false; panel.prompt = "使用此文件夹"
        panel.message = "在 iCloud Drive 中选择或新建 Keylane 同步文件夹。其他 Mac 选择同一文件夹。该文件夹中的同步资料可由有访问权限的人读取。"
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let values = try url.resourceValues(forKeys: [.isUbiquitousItemKey])
            guard values.isUbiquitousItem == true else { status = "请选择 iCloud Drive 内的文件夹。"; return }
            let bookmark = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            defaults.set(bookmark, forKey: "sync.folderBookmark"); defaults.set(url.lastPathComponent, forKey: "sync.folderName")
            folderName = url.lastPathComponent; generation = UUID(); stopWatcher()
            if enableAfter { setEnabled(true) } else { schedule() }
        } catch { status = "无法保存所选文件夹的访问权限。" }
    }
    func syncNow() { schedule(delay: 0) }
    enum RecoveryKind { case syncProjection, completeConversation }
    func recoveryURL(_ kind: RecoveryKind) -> URL? {
        switch kind {
        case .syncProjection:
            guard let bookmark = defaults.data(forKey: "sync.folderBookmark") else { return nil }
            return local.appendingPathComponent(SyncHash.digest(bookmark) + "/Recovery", isDirectory: true)
        case .completeConversation:
            return local.deletingLastPathComponent().appendingPathComponent("AI/SyncRecovery", isDirectory: true)
        }
    }
    func revealRecovery(_ kind: RecoveryKind) {
        guard let recovery = recoveryURL(kind), FileManager.default.fileExists(atPath: recovery.path) else {
            status = "尚无此类本机恢复副本。"; return
        }
        NSWorkspace.shared.open(recovery)
    }
    private func stopWatcher() {
        watcher?.stop(); watcher = nil; watcherReady = false
        watcherObservers.forEach(NotificationCenter.default.removeObserver); watcherObservers = []
        if watcherAccess, let watcherFolder { watcherFolder.stopAccessingSecurityScopedResource() }
        watcherFolder = nil; watcherAccess = false
    }
    /// iCloud may advertise a document before it has any local directory entry. Discovery is
    /// scoped to the explicitly chosen directory and remains on the main run loop.
    private func discoveredFiles(in folder: URL) throws -> [URL] {
        if watcherFolder?.standardizedFileURL != folder.standardizedFileURL || watcher == nil {
            stopWatcher(); watcherFolder = folder; watcherAccess = folder.startAccessingSecurityScopedResource()
            let query = NSMetadataQuery()
            query.searchScopes = [folder]
            query.predicate = NSPredicate(format: "%K LIKE %@", NSMetadataItemFSNameKey, "*.json")
            for name in [Notification.Name.NSMetadataQueryDidFinishGathering, Notification.Name.NSMetadataQueryDidUpdate] {
                watcherObservers.append(NotificationCenter.default.addObserver(forName: name, object: query, queue: .main) { [weak self, weak query] _ in
                    guard let self, let query, self.watcher === query, self.started, self.enabled else { return }
                    self.watcherReady = true; self.schedule()
                })
            }
            watcher = query
            guard query.start() else { stopWatcher(); throw SyncError.unavailable }
        }
        guard watcherReady, let watcher else { throw SyncError.unavailable }
        let directory = folder.appendingPathComponent("KeylaneSync-v1/devices", isDirectory: true).standardizedFileURL
        watcher.disableUpdates(); defer { watcher.enableUpdates() }
        return watcher.results.compactMap { ($0 as? NSMetadataItem)?.value(forAttribute: NSMetadataItemURLKey) as? URL }
            .filter { $0.deletingLastPathComponent().standardizedFileURL == directory }
    }
    private func startTimer() {
        // No timers or database reads while disabled. One coalesced serial pass per minute is
        // also the fallback for local database edits and iCloud downloads completing remotely.
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.schedule(delay: 0) }
        timer?.tolerance = 10
    }
    private func schedule(delay: TimeInterval = 2) {
        guard started, enabled else { return }
        if running { pendingChanges = true; return }
        queued?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.run() }
        queued = work; DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    private func run() {
        guard enabled, !running, let bookmark = defaults.data(forKey: "sync.folderBookmark") else { return }
        running = true; pendingChanges = false; busy = true; status = "正在同步…"
        let token = generation, selected = categories, local = local, device = deviceID, name = Host.current().localizedName ?? "Mac"
        let contributions = model?.launcherModules?.syncContributions ?? []
        worker.async { [weak self] in
            var applied = Set<SyncCategory>()
            let allowed = { [weak self] () -> Bool in
                guard let self else { return false }
                return DispatchQueue.main.sync { self.enabled && self.generation == token }
            }
            let result = Result { () -> ([SyncManifest], [SyncCategory: Int], Set<SyncCategory>) in
                guard allowed() else { throw SyncError.cancelled }
                var stale = false
                let folder = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
                guard !stale, FileManager.default.isUbiquitousItem(at: folder) else { throw SyncError.unavailable }
                let access = folder.startAccessingSecurityScopedResource(); defer { if access { folder.stopAccessingSecurityScopedResource() } }
                let discovered: [URL] = try DispatchQueue.main.sync {
                    guard let self, self.enabled, self.generation == token else { throw SyncError.cancelled }
                    return try self.discoveredFiles(in: folder)
                }
                let transport = try SyncDriveTransport(directory: folder.appendingPathComponent("KeylaneSync-v1", isDirectory: true), discoveredManifests: discovered)
                return try Self.synchronize(local: local, journalID: SyncHash.digest(bookmark), deviceID: device, transport: transport, contributions: contributions, categories: selected, name: name,
                    allowed: allowed, didApply: { applied.insert($0) })
            }
            let appliedCategories = applied
            DispatchQueue.main.async {
                guard let self else { return }; self.running = false; self.busy = false
                if !appliedCategories.isEmpty {
                    self.model?.syncDidApply(appliedCategories)
                    NotificationCenter.default.post(name: .keylaneSyncApplied, object: nil, userInfo: ["categories": appliedCategories])
                }
                guard self.generation == token, self.enabled else { if self.enabled { self.schedule() }; return }
                switch result {
                case .success(let (devices, counts, _)):
                    self.devices = devices; self.counts = counts; self.lastSync = .now
                    self.status = "已与 iCloud Drive 文件夹同步，其他设备下载可能稍有延迟"
                case .failure(let error):
                    self.status = (error as? SyncCategoryFailures)?.localizedDescription ?? (error as? SyncError)?.localizedDescription ?? (error as? ClipboardError)?.localizedDescription ?? (error as? ConfigurationError)?.localizedDescription ?? "同步未完成，本机资料仍保留。请检查 iCloud Drive 后重试。"
                }
                if self.pendingChanges { self.pendingChanges = false; self.schedule() }
            }
        }
    }
    static func synchronize(local: URL, journalID: String, deviceID: UUID, transport: SyncDriveTransport, contributions: [LauncherSyncContribution], categories: Set<SyncCategory>, name: String,
                            allowed: () -> Bool = { true }, didApply: (SyncCategory) -> Void = { _ in }) throws -> ([SyncManifest], [SyncCategory: Int], Set<SyncCategory>) {
        let selected = contributions.filter { categories.contains($0.category) }
        guard Set(selected.map(\.category)).count == selected.count else { throw SyncError.invalidData }
        return try SyncEngine.run(local: local.appendingPathComponent(journalID, isDirectory: true), transport: transport,
            participants: selected.map { $0.make(local.deletingLastPathComponent()) },
            name: name, deviceID: deviceID, allowed: allowed, didApply: didApply)
    }
}

extension Notification.Name { static let keylaneSyncApplied = Notification.Name("org.keylane.sync.applied") }

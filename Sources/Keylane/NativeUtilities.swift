import AppKit
import Combine
import Contacts
import CoreServices
import KeylaneCore

private enum UtilityVerification {
    static func record(_ module: String, count: Int) {
        guard ProcessInfo.processInfo.environment["KEYLANE_UTILITIES_ACCEPTANCE"] == "1" else { return }
        let path = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Keylane/Diagnostics/utility-" + module + ".json")
        let report: [String: Any] = ["count": count, "timestamp": Date().timeIntervalSince1970]
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONSerialization.data(withJSONObject: report) { try? data.write(to: path, options: .atomic) }
        }
    }
}

enum UtilityActions {
    @discardableResult
    static func copy(_ value: String) -> Bool {
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(value, forType: .string)
    }

    static func openApplication(_ identifier: String) {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }
}

final class SystemShortcutsController: ObservableObject {
    enum FolderLayout: Equatable {
        case awaitingFirstResult
        case settled([SystemShortcutFolder]?)
    }

    @Published private(set) var entries: [SystemShortcut] = []
    @Published private(set) var folderLayout: FolderLayout = .awaitingFirstResult
    private(set) var duplicateTitles: Set<String> = []
    @Published private(set) var loading = false
    @Published private(set) var runningID: String?
    @Published private(set) var message = ""
    @Published private(set) var icons: [String: NSImage] = [:]
    private var iconAccess: IconAccess = .inactive
    private enum IconAccess { case inactive, loading, allowed, denied, unavailable }
    @Published var disabledIDs: Set<String> {
        didSet { UserDefaults.standard.set(Array(disabledIDs), forKey: "systemShortcuts.disabled") }
    }
    private let catalogQueue = DispatchQueue(label: "org.keylane.shortcuts.catalog", qos: .utility)
    private let folderQueue = DispatchQueue(label: "org.keylane.shortcuts.folders", qos: .utility)
    private let runQueue = DispatchQueue(label: "org.keylane.shortcuts.run", qos: .userInitiated)
    private let iconQueue = DispatchQueue(label: "org.keylane.shortcuts.icons", qos: .utility)
    private let loadsIcons: Bool
    private let executable: URL
    private var iconPermissionRequested = false
    private var iconGeneration = 0
    private var iconRequest: DispatchWorkItem?
    private var catalogRequest: ExtensionProcessRequest?
    private var folderRequest: ExtensionProcessRequest?
    private var folderTimeoutWork: DispatchWorkItem?
    private let folderRefreshTimeout: TimeInterval
    private var runRequest: ExtensionProcessRequest?
    private var active: Bool
    private var lastRefresh = Date.distantPast
    private var refreshWhenIdle = false
    private var launcherRefresh: Timer?
    @Published private(set) var executionMessage = ""

    init(loadsIcons: Bool = true, active: Bool = true,
         executable: URL = URL(fileURLWithPath: "/usr/bin/shortcuts"), folderRefreshTimeout: TimeInterval = 20) {
        self.executable = executable
        self.folderRefreshTimeout = folderRefreshTimeout
        self.active = active
        self.loadsIcons = loadsIcons
        disabledIDs = Set(UserDefaults.standard.stringArray(forKey: "systemShortcuts.disabled") ?? [])
    }

    func start() { active = true; refresh() }

    func launcherShown() {
        refresh(force: true, requestIconPermission: false)
        guard launcherRefresh == nil else { return }
        let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer, forMode: .common)
        launcherRefresh = timer
    }

    func launcherHidden() {
        launcherRefresh?.invalidate()
        launcherRefresh = nil
    }

    deinit { launcherRefresh?.invalidate() }

    func stop() {
        active = false
        launcherHidden()
        refreshWhenIdle = false
        duplicateTitles = []
        iconPermissionRequested = false
        catalogRequest?.cancel()
        catalogRequest = nil
        stopFolderRefresh()
        folderLayout = .awaitingFirstResult
        runRequest?.cancel()
        runRequest = nil
        iconGeneration += 1
        iconRequest?.cancel()
        iconRequest = nil
        icons = [:]
        iconAccess = .inactive
        entries = []
        loading = false
        runningID = nil
        message = ""
        executionMessage = ""
        lastRefresh = .distantPast
    }

    func refresh(force: Bool = false, requestIconPermission: Bool = true) {
        guard active else { return }
        if force && loadsIcons && requestIconPermission { iconPermissionRequested = true }
        if loading {
            refreshWhenIdle = refreshWhenIdle || force
            return
        }
        guard force || Date().timeIntervalSince(lastRefresh) >= 15 else { return }
        lastRefresh = Date()
        loading = true
        let request = ExtensionProcessRequest()
        catalogRequest = request
        catalogQueue.async { [weak self, executable] in
            let result = Self.readShortcutList(executable: executable, request: request)
            let records = result.map(SystemShortcut.parse)
            DispatchQueue.main.async {
                guard let self, self.catalogRequest === request else { return }
                self.catalogRequest = nil
                self.loading = false
                if let records {
                    let changed = self.entries != records
                    if changed {
                        self.duplicateTitles = Set(Dictionary(grouping: records, by: \.name)
                            .filter { $0.value.count > 1 }.keys)
                        self.entries = records
                        let currentIDs = Set(records.map(\.id))
                        if !Set(self.icons.keys).isSubset(of: currentIDs) {
                            self.icons = self.icons.filter { currentIDs.contains($0.key) }
                        }
                    }
                    if !self.message.isEmpty { self.message = "" }
                    self.refreshIcons(force: changed || self.iconPermissionRequested)
                    UtilityVerification.record("shortcuts", count: records.count)
                } else {
                    self.message = "暂时无法读取快捷指令，将自动重试。"
                    self.refreshIcons(force: false)
                }
                if self.refreshWhenIdle {
                    self.refreshWhenIdle = false
                    self.refresh(force: true, requestIconPermission: false)
                }
            }
        }
    }

    func refreshFolders() {
        guard active, folderRequest == nil else { return }
        let request = ExtensionProcessRequest()
        folderRequest = request
        let timeout = DispatchWorkItem { [weak self, weak request] in
            guard let self, let request, self.folderRequest === request else { return }
            request.cancel()
            // Release the UI even if the cancelled subprocess has not yet
            // closed its pipe. A late result cannot displace this snapshot.
            self.finishFolderRefresh(request, result: nil)
        }
        folderTimeoutWork = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + folderRefreshTimeout, execute: timeout)
        folderQueue.async { [weak self, executable] in
            let result = Self.readFolders(executable: executable, request: request)
            DispatchQueue.main.async { self?.finishFolderRefresh(request, result: result) }
        }
    }

    private func finishFolderRefresh(_ request: ExtensionProcessRequest, result: [SystemShortcutFolder]?) {
        guard folderRequest === request else { return }
        folderRequest = nil
        folderTimeoutWork?.cancel()
        folderTimeoutWork = nil
        // Publish readiness and the layout together; the reveal must never see
        // "ready" paired with the provisional flat list on successful reads.
        let snapshot = FolderLayout.settled(result)
        if folderLayout != snapshot { folderLayout = snapshot }
    }

    func stopFolderRefresh() {
        folderRequest?.cancel()
        folderRequest = nil
        folderTimeoutWork?.cancel()
        folderTimeoutWork = nil
    }

    private static func readFolders(executable: URL, request: ExtensionProcessRequest) -> [SystemShortcutFolder]? {
        guard let names = readShortcutList(executable: executable, options: ["--folders"], request: request) else {
            return nil
        }
        var folders: [SystemShortcutFolder] = []
        for folder in SystemShortcut.parse(names) {
            guard let output = readShortcutList(executable: executable, options: ["--folder-name", folder.id],
                                                request: request) else { return nil }
            let ids = Set(SystemShortcut.parse(output).map(\.id))
            folders.append(SystemShortcutFolder(id: folder.id, name: folder.name, shortcutIDs: ids))
        }
        return request.isCancelled ? nil : folders
    }

    func icon(forCommandID commandID: String) -> NSImage? {
        guard commandID.hasPrefix("shortcut:") else { return nil }
        return icons[String(commandID.dropFirst("shortcut:".count))]
    }

    private func refreshIcons(force: Bool) {
        guard active, loadsIcons, iconAccess != .loading, !entries.isEmpty else { return }
        let prompt = iconPermissionRequested
        iconPermissionRequested = false
        // Listing and running shortcuts use the CLI. Artwork is optional and must
        // never start the graphical app, even when entering Shortcuts settings.
        guard let application = ShortcutIconReader.runningApplication() else { return }
        let ids = entries.map(\.id)
        let previousAccess = iconAccess
        let needsImages = force || prompt || previousAccess != .allowed || Set(ids) != Set(icons.keys)
        iconAccess = .loading
        let ticket = iconGeneration
        let request = DispatchWorkItem {}
        iconRequest = request

        iconQueue.async { [weak self] in
            guard !request.isCancelled else { return }
            let permission = ShortcutIconReader.permissionStatus(in: application, prompt: prompt)
            guard permission == noErr else {
                DispatchQueue.main.async {
                    guard let self, self.iconGeneration == ticket else { return }
                    if permission == -1743 || permission == -1744 { self.icons = [:] }
                    self.finishIconRefresh(permission == -1743 || permission == -1744 ? .denied : .unavailable,
                                           ids: ids)
                }
                return
            }
            if !needsImages {
                DispatchQueue.main.async {
                    guard let self, self.iconGeneration == ticket else { return }
                    self.finishIconRefresh(.allowed, ids: ids)
                }
                return
            }
            var rendered: [String: CGImage] = [:]
            var denied = false
            var disconnected = false
            for id in ids where !request.isCancelled {
                do { rendered[id] = try ShortcutIconReader.image(id: id, in: application) }
                catch let error as NSError {
                    if error.code == -1743 || error.code == -1744 { denied = true; break }
                    if error.code == -1712 || error.code == -600 { disconnected = true; break }
                }
            }
            let result = rendered
            let authorizationLost = denied
            let targetDisconnected = disconnected
            DispatchQueue.main.async {
                guard let self, self.iconGeneration == ticket, self.active else { return }
                if authorizationLost {
                    self.icons = [:]
                    self.finishIconRefresh(.denied, ids: ids)
                    return
                }
                if targetDisconnected {
                    self.finishIconRefresh(.unavailable, ids: ids)
                    return
                }
                let currentIDs = Set(self.entries.map(\.id))
                self.icons = result.filter { currentIDs.contains($0.key) }.mapValues {
                    NSImage(cgImage: $0, size: .zero)
                }
                self.finishIconRefresh(self.icons.isEmpty ? .unavailable : .allowed, ids: ids)
                UtilityVerification.record("shortcut-icons", count: self.icons.count)
            }
        }
    }

    private func finishIconRefresh(_ access: IconAccess, ids: [String]) {
        iconAccess = access
        if iconPermissionRequested || ids != entries.map(\.id) { refreshIcons(force: true) }
    }

    enum RunStatus: Equatable {
        case started, busy, completed, interrupted, failed(Int32), unavailable

        var message: String {
            switch self {
            case .started: "正在运行…"
            case .busy: "已有快捷指令正在运行，请等待它完成。"
            case .completed: "快捷指令已完成。"
            case .interrupted: "快捷指令进程已中断，无法确认结果。"
            case .failed(let code): "系统快捷指令返回错误（退出码 \(code)）。"
            case .unavailable: "无法启动系统快捷指令。"
            }
        }
    }

    func run(_ id: String, feedback: @escaping (RunStatus) -> Void = { _ in }) {
        guard active, UUID(uuidString: id) != nil, !disabledIDs.contains(id) else { return }
        guard runningID == nil else { feedback(.busy); return }
        runningID = id
        executionMessage = RunStatus.started.message
        let request = ExtensionProcessRequest()
        runRequest = request
        feedback(.started)
        runQueue.async { [weak self, executable] in
            let process = Process()
            process.executableURL = executable
            process.arguments = ["run", id]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            let status: RunStatus
            do {
                try request.launch(process)
                defer { request.finished() }
                // Interactive shortcuts can wait for user input or a permission dialog.
                process.waitUntilExit()
                if process.terminationReason != .exit {
                    status = .interrupted
                } else if process.terminationStatus == 0 {
                    status = .completed
                } else {
                    status = .failed(process.terminationStatus)
                }
            } catch {
                status = .unavailable
            }
            DispatchQueue.main.async {
                guard let self, self.runRequest === request else { return }
                self.runRequest = nil
                self.executionMessage = status.message
                self.runningID = nil
                feedback(status)
            }
        }
    }

    private static func readShortcutList(executable: URL, options: [String] = [], request: ExtensionProcessRequest) -> String? {
        let process = Process()
        process.executableURL = executable
        process.arguments = ["list"] + options + ["--show-identifiers"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        do { try request.launch(process) } catch { return nil }
        defer { request.finished() }
        let stop = DispatchWorkItem { request.cancel() }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 12, execute: stop)
        defer { stop.cancel() }
        var bytes = Data()
        var overflow = false
        while let chunk = try? pipe.fileHandleForReading.read(upToCount: 16384), !chunk.isEmpty {
            if bytes.count + chunk.count <= 2 * 1024 * 1024 { bytes.append(chunk) }
            else { overflow = true }
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0, !overflow, !request.isCancelled else { return nil }
        return String(data: bytes, encoding: .utf8)
    }
}

enum ContactSortOrder: String, CaseIterable {
    static let preferenceKey = "contacts.sortOrder"
    case familyName, givenName

    var title: String { self == .familyName ? "姓氏" : "名字" }
}

struct ContactSummary: Identifiable, Equatable, Sendable {
    struct Field: Equatable, Sendable {
        let label: String
        let value: String
    }

    let id: String
    let name: String
    let givenName: String
    let familyName: String
    let organization: String
    let phoneFields: [Field]
    let emailFields: [Field]
    let thumbnail: Data?
    let searchable: String

    init(contact: CNContact) {
        id = contact.identifier
        givenName = contact.givenName.trimmingCharacters(in: .whitespacesAndNewlines)
        familyName = contact.familyName.trimmingCharacters(in: .whitespacesAndNewlines)
        organization = contact.organizationName
        let formatted = CNContactFormatter.string(from: contact, style: .fullName) ?? ""
        name = formatted.isEmpty ? (organization.isEmpty ? "未命名联系人" : organization) : formatted
        phoneFields = Self.fields(contact.phoneNumbers, fallback: "电话") { $0.stringValue }
        emailFields = Self.fields(contact.emailAddresses, fallback: "邮箱") { String($0) }
        thumbnail = contact.isKeyAvailable(CNContactThumbnailImageDataKey) ? contact.thumbnailImageData : nil
        let phones = phoneFields.map(\.value)
        searchable = ([name, givenName, familyName, contact.nickname, organization] + phones +
                      emailFields.map(\.value) + phones.map { $0.filter(\.isNumber) }).joined(separator: " ")
    }

    var phones: [String] { phoneFields.map(\.value) }
    var emails: [String] { emailFields.map(\.value) }
    var firstValue: String? { phoneFields.first?.value ?? emailFields.first?.value }

    var listDetail: String {
        ([organization == name ? "" : organization, firstValue ?? ""]).filter(Self.hasContent).joined(separator: " · ")
    }

    var initials: String {
        let fallback = Self.hasContent(organization) ? organization.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let first = givenName.first ?? familyName.first ?? fallback.first
        guard let first else { return "" }
        let latinName = [givenName, familyName].allSatisfy { Self.section(for: $0) != "#" }
        if latinName, let given = givenName.first, let family = familyName.first {
            return String([given, family]).uppercased()
        }
        if Self.section(for: String(first)) == "#", let family = familyName.first { return String(family) }
        return String(first).uppercased()
    }

    func sortName(_ order: ContactSortOrder) -> String {
        let names = order == .familyName ? [familyName, givenName] : [givenName, familyName]
        return names.first(where: Self.hasContent) ?? organization.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func section(for value: String) -> String {
        let folded = value.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: .current).uppercased()
        guard let letter = folded.first, ("A"..."Z").contains(letter) else { return "#" }
        return String(letter)
    }

    private static func fields<Value>(_ items: [CNLabeledValue<Value>], fallback: String,
                                      value: (Value) -> String) -> [Field] {
        items.compactMap {
            let text = value($0.value)
            guard hasContent(text) else { return nil }
            let label = $0.label.map { CNLabeledValue<Value>.localizedString(forLabel: $0) } ?? fallback
            return Field(label: hasContent(label) ? label : fallback, value: text)
        }
    }

    private static func hasContent(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

final class ContactsController: ObservableObject {
    @Published private(set) var access: CNAuthorizationStatus = .notDetermined
    @Published private(set) var visible: [ContactSummary] = []
    @Published private(set) var selectedID: String?
    @Published private(set) var loading = false
    @Published private(set) var requesting = false
    @Published private(set) var error = ""
    @Published var query = "" { didSet { if oldValue != query { updateResults() } } }
    @Published var sortOrder: ContactSortOrder {
        didSet {
            guard oldValue != sortOrder else { return }
            defaults.set(sortOrder.rawValue, forKey: ContactSortOrder.preferenceKey)
            contacts = Self.sorted(contacts, by: sortOrder)
            updateResults()
        }
    }
    private let defaults: UserDefaults
    private var fetch: Task<Void, Never>?
    private var contacts: [ContactSummary] = []
    private var observation: NSObjectProtocol?
    private var generation = 0
    private var active = false
    private let authorizationStatus: () -> CNAuthorizationStatus
    private let loadContacts: () throws -> [ContactSummary]
    private let notifications: NotificationCenter

    init(authorizationStatus: @escaping () -> CNAuthorizationStatus = { CNContactStore.authorizationStatus(for: .contacts) },
         loadContacts: @escaping () throws -> [ContactSummary] = ContactsController.readContacts,
         notifications: NotificationCenter = .default, defaults: UserDefaults = .standard) {
        self.authorizationStatus = authorizationStatus
        self.loadContacts = loadContacts
        self.notifications = notifications
        self.defaults = defaults
        sortOrder = defaults.string(forKey: ContactSortOrder.preferenceKey).flatMap(ContactSortOrder.init(rawValue:)) ?? .familyName
    }

    var canRead: Bool { access == .authorized }
    var selected: ContactSummary? { visible.first { $0.id == selectedID } }
    func start() {
        active = true
        if observation == nil {
            observation = notifications.addObserver(forName: .CNContactStoreDidChange, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        }
        refresh()
    }

    func stop() {
        active = false
        generation += 1
        fetch?.cancel()
        fetch = nil
        if let observation { notifications.removeObserver(observation) }
        observation = nil
        error = ""
        contacts = []
        visible = []
        selectedID = nil
        loading = false
    }

    func requestAccess() {
        guard CNContactStore.authorizationStatus(for: .contacts) == .notDetermined, !requesting else { return }
        requesting = true
        CNContactStore().requestAccess(for: .contacts) { [weak self] _, failure in
            DispatchQueue.main.async {
                self?.access = CNContactStore.authorizationStatus(for: .contacts)
                self?.requesting = false
                self?.refresh()
                if failure != nil { self?.error = "无法完成联系人授权。" }
            }
        }
    }

    func refresh() {
        guard active else { return }
        access = authorizationStatus()
        generation += 1
        let ticket = generation
        fetch?.cancel()
        fetch = nil
        error = ""
        guard canRead else {
            contacts = []; updateResults(); loading = false
            return
        }
        loading = true
        let order = sortOrder
        fetch = Task.detached(priority: .userInitiated) { [weak self, loadContacts] in
            guard !Task.isCancelled else { return }
            let result = Result { try Self.sorted(loadContacts(), by: order) }
            guard !Task.isCancelled else { return }
            DispatchQueue.main.async {
                guard let self, self.generation == ticket else { return }
                guard self.authorizationStatus() == .authorized else {
                    self.refresh()
                    return
                }
                self.fetch = nil
                self.loading = false
                switch result {
                case .success(let rows):
                    self.contacts = self.sortOrder == order ? rows : Self.sorted(rows, by: self.sortOrder)
                    self.updateResults()
                    UtilityVerification.record("contacts", count: rows.count)
                case .failure:
                    self.contacts = []
                    self.updateResults()
                    self.error = "无法读取联系人，请刷新或检查系统权限。"
                }
            }
        }
    }

    static func readContacts() throws -> [ContactSummary] {
        let keys: [CNKeyDescriptor] = [CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactNicknameKey as NSString, CNContactOrganizationNameKey as NSString,
            CNContactPhoneNumbersKey as NSString, CNContactEmailAddressesKey as NSString,
            CNContactThumbnailImageDataKey as NSString]
        let request = CNContactFetchRequest(keysToFetch: keys)
        var rows: [ContactSummary] = []
        try CNContactStore().enumerateContacts(with: request) { contact, stop in
            if Task.isCancelled { stop.pointee = true }
            else { rows.append(ContactSummary(contact: contact)) }
        }
        return rows
    }

    @discardableResult
    func copy(_ value: String, for contactID: String, to pasteboard: NSPasteboard = .general) -> Bool {
        guard let contact = authorizedSelection(contactID),
              value == contact.name || contact.phones.contains(value) || contact.emails.contains(value) else { return false }
        pasteboard.clearContents()
        return pasteboard.setString(value, forType: .string)
    }

    func authorizedSelection(_ contactID: String) -> ContactSummary? {
        guard active else { return nil }
        guard authorizationStatus() == .authorized else { refresh(); return nil }
        return selected.flatMap { $0.id == contactID ? $0 : nil }
    }

    private static func sorted(_ contacts: [ContactSummary], by order: ContactSortOrder) -> [ContactSummary] {
        contacts.map { contact in
            let name = contact.sortName(order)
            return (contact, name, ContactSummary.section(for: name))
        }.sorted { lhs, rhs in
            if lhs.2 != rhs.2 { return lhs.2 < rhs.2 }
            let order = lhs.1.localizedStandardCompare(rhs.1)
            if order != .orderedSame { return order == .orderedAscending }
            let fullNameOrder = lhs.0.name.localizedStandardCompare(rhs.0.name)
            return fullNameOrder == .orderedSame ? lhs.0.id < rhs.0.id : fullNameOrder == .orderedAscending
        }.map { $0.0 }
    }

    private func updateResults() {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let matches = contacts.filter { entry in terms.allSatisfy { entry.searchable.localizedCaseInsensitiveContains($0) } }
        if visible != matches { visible = matches }
        if !matches.contains(where: { $0.id == selectedID }), selectedID != matches.first?.id { selectedID = matches.first?.id }
    }

    func select(_ id: String) {
        if selectedID != id, visible.contains(where: { $0.id == id }) { selectedID = id }
    }
    func move(_ delta: Int) {
        let index = visible.firstIndex { $0.id == selectedID } ?? 0
        let next = NavigationBounds.move(index, by: delta, count: visible.count)
        if visible.indices.contains(next) { select(visible[next].id) }
    }
}

final class DictionaryController: ObservableObject {
    @Published private(set) var term = ""
    @Published private(set) var words: [DictionaryWord] = []
    @Published private(set) var selectedID: String?
    var selected: DictionaryWord? { words.first { $0.id == selectedID } }
    var definition: String? { selected?.definition }
    @Published private(set) var loading = false
    var initialTerm = ""
    static let maximumTermLength = 256
    private let worker = DispatchQueue(label: "org.keylane.dictionary", qos: .userInitiated)
    private let lookup: (String, ExtensionProcessRequest) -> [DictionaryWord]
    private var pending: (job: DispatchWorkItem, request: ExtensionProcessRequest)?
    private var generation = 0

    init() { lookup = DictionaryProcess.search }

    init(lookup: @escaping (String, ExtensionProcessRequest) -> [DictionaryWord]) {
        self.lookup = lookup
    }

    convenience init(lookup: @escaping (String) -> String?) {
        self.init { word, _ in lookup(word).map { [.init(word: word, entries: [.plain($0)])] } ?? [] }
    }

    func select(_ id: String) {
        if words.contains(where: { $0.id == id }), selectedID != id { selectedID = id }
    }

    func move(_ delta: Int) {
        guard !words.isEmpty else { return }
        let index = words.firstIndex { $0.id == selectedID } ?? 0
        select(words[NavigationBounds.move(index, by: delta, count: words.count)].id)
    }

    var termTooLong: Bool { term.utf16.count > Self.maximumTermLength }
    var canSubmit: Bool { !loading && !termTooLong }

    static func definition(for term: String) -> String? {
        let text = term.trimmingCharacters(in: .whitespacesAndNewlines)
        let length = text.utf16.count
        guard (1...maximumTermLength).contains(length) else { return nil }
        return DCSCopyTextDefinition(nil, text as CFString, CFRange(location: 0, length: length))?.takeRetainedValue() as String?
    }

    func search(_ query: String) {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard term != text else { return }
        generation += 1
        let ticket = generation
        pending?.job.cancel()
        pending?.request.cancel()
        pending = nil
        term = text
        words = []
        selectedID = nil
        loading = !term.isEmpty && !termTooLong
        guard loading else { return }
        let request = ExtensionProcessRequest()
        let job = DispatchWorkItem { [weak self, lookup] in
            guard !request.isCancelled else { return }
            let result = lookup(text, request)
            DispatchQueue.main.async {
                guard let self, self.generation == ticket else { return }
                self.pending = nil
                self.words = result
                self.selectedID = result.first?.id
                self.loading = false
            }
        }
        pending = (job, request)
        worker.asyncAfter(deadline: .now() + 0.12, execute: job)
    }

    func copyDefinition(for expectedTerm: String, to pasteboard: NSPasteboard = .general) -> Bool {
        guard expectedTerm == term, !loading, let definition else { return false }
        pasteboard.clearContents()
        return pasteboard.setString(definition, forType: .string)
    }

    static func dictionaryURL(for term: String) -> URL? {
        var components = URLComponents()
        components.scheme = "dict"
        components.path = term
        return components.url
    }

    func openDictionary(word: String? = nil, onFailure reportFailure: @escaping () -> Void) {
        guard !termTooLong else { return }
        let target = word ?? term
        let workspace = NSWorkspace.shared
        guard let application = workspace.urlForApplication(withBundleIdentifier: "com.apple.Dictionary") else {
            reportFailure()
            return
        }
        let completion: (NSRunningApplication?, Error?) -> Void = { _, error in
            if error != nil { DispatchQueue.main.async { reportFailure() } }
        }
        if target.isEmpty {
            workspace.openApplication(at: application, configuration: .init(), completionHandler: completion)
        } else if let url = Self.dictionaryURL(for: target) {
            workspace.open([url], withApplicationAt: application, configuration: .init(), completionHandler: completion)
        }
    }
}

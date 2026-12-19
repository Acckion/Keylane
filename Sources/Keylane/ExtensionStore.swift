import AppKit
import Combine
import ImageIO
import KeylaneCore
import SwiftUI

final class ExtensionStoreController: ObservableObject {
    private static let pageID = PageID(rawValue: "ExtensionStore")
    private static let symbol = "storefront"

    let background = ExtensionBackgroundPreferences()
    let searchVisibility = ExtensionSearchVisibility()
    fileprivate let catalog = RaycastPublicCatalog()
    @Published private var index: RaycastPublicCatalog.Index?
    private let details = RaycastPublicCatalog.DetailCache()
    var metadata: [String: RaycastPublicCatalog.Details] { details.metadata }
    @Published private(set) var selected: String?
    @Published private(set) var detail: String?
    @Published private(set) var focusedPreferences: String?
    private var detailSource: RaycastStoreSource?
    private let commandFormRequests = PassthroughSubject<LauncherAction.ArgumentForm, Never>()
    var commandForms: AnyPublisher<LauncherAction.ArgumentForm, Never> { commandFormRequests.eraseToAnyPublisher() }
    private weak var model: Model?
    private static let detailID = PageID(rawValue: "ExtensionStoreDetail")
    @Published private(set) var detailIcon: NSImage?
    fileprivate func setDetailIcon(_ image: NSImage?, slug: String) {
        if detail == slug { detailIcon = image }
    }
    @Published private(set) var query = ""
    @Published private(set) var category = "all" {
        didSet { leaveUpdateList() }
    }
    @Published private(set) var status: String?
    @Published private(set) var refresh = 0
    private var loadedDirectory = false
    private var installer = RaycastStoreInstaller()
    private(set) var backend: RaycastStoreInstallCoordinator? {
        didSet { leaveUpdateList() }
    }
    var backendReady: Bool { backend != nil }
    var runtimePreference: ExtensionRuntimePreference {
        .init(defaults: .standard, selector: profilePreferenceKey)
    }
    private(set) var runtimeID = UUID()
    let runtimeChanges = PassthroughSubject<Void, Never>()
    var canPauseRuntime: Bool {
        backendReady && !configuring && pendingInstallations.isEmpty && !updating &&
            savingToolAuthorization == nil && savingAIRequestAuthorization == nil
    }

    @MainActor func pauseRuntime() async {
        guard canPauseRuntime, let retiring = backend else { return }
        configuring = true
        defer { configuring = false }
        runtimePreference.setPaused(true)
        runtimeID = UUID()
        backend = nil
        installer = RaycastStoreInstaller()
        #if KEYLANE_LOCAL_STORE_TEST
        stopTrial()
        #endif
        runtimeChanges.send()
        let modules = launcherModules
        launcherModules.removeAll()
        installed.removeAll()
        presentation = .init()
        inventoryStatus = nil
        configurationError = nil
        if let registry = model?.launcherModules {
            for (id, state) in modules where state.installed {
                let key = ModuleID(rawValue: Self.settingsID(id))
                do { try registry.uninstall(key) }
                catch {
                    // Activation already revoked. Let any current catalog transaction finish.
                    await Task.yield()
                    do { try registry.uninstall(key) }
                    catch { configurationError = "扩展已停用，部分列表将在重启后刷新。" }
                }
            }
        }
        await retiring.retireRuntimeAndWait()
    }
    @Published var configuring = false
    @Published var configurationError: String?
    @Published var canReplaceIncompatibleProfile = false
    #if KEYLANE_LOCAL_STORE_TEST
    @Published private(set) var trial = PrebuiltTrial()
    private var trialTask: Task<Void, Never>?
    private var packageDownload: Task<Void, Never>?
    @Published private var packageStatus = [String: String]()
    @MainActor lazy var prebuiltInbox = PrebuiltExtensionInbox(
        inbox: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Keylane/PrebuiltInbox", isDirectory: true),
        config: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config", isDirectory: true))
    #endif
    static let developerModeKey = "extensionStore.developerToolsEnabled"
    @Published private(set) var developerMode = UserDefaults.standard.bool(forKey: developerModeKey)
    @Published private(set) var developerDiagnostic: String?
    var developerExamples: RaycastStoreInstallation? { installed[MacOSReviewedDeveloperExamples.slug] }
    var developerBusy: Bool { pendingInstallations.contains(MacOSReviewedDeveloperExamples.slug) }

    @MainActor func setDeveloperMode(_ enabled: Bool) async {
        guard !developerBusy, enabled != developerMode else { return }
        if let receipt = developerExamples, receipt.enabled != enabled {
            await mutate(receipt.source, operation: .toggle(enabled))
            guard developerExamples?.enabled == enabled else { return }
        }
        #if KEYLANE_LOCAL_STORE_TEST
        if !enabled { TrialProcesses.enabled = false; TrialFetch.enabled = false; stopTrial() }
        #endif
        developerMode = enabled
        UserDefaults.standard.set(enabled, forKey: Self.developerModeKey)
    }

    @Published var requestedExampleImport = false
    @MainActor func requestExampleImport() {
        guard developerMode, developerExamples == nil else { return }
        if backendReady { Task { await importDeveloperExamples() } }
        else if canConfigure && !canReplaceIncompatibleProfile {
            if runtimePreference.shouldConnect {
                (NSApp.delegate as? Delegate)?.connectInstalledMacOSExtensions {
                    Task { await self.importDeveloperExamples() }
                }
            } else { requestedExampleImport = true }
        }
    }

    @MainActor func importDeveloperExamples() async {
        guard developerMode, backendReady, developerExamples == nil else { return }
        await mutate(MacOSReviewedDeveloperExamples.source, operation: .installDeveloperExamples)
    }

    @MainActor func removeDeveloperExamples() async {
        guard let receipt = developerExamples else { return }
        await mutate(receipt.source, operation: .uninstall)
    }

    @MainActor func inspectDeveloperExamples() async {
        guard let backend, let receipt = developerExamples, receipt.enabled else {
            developerDiagnostic = !backendReady ? "请先启用扩展。" : "API Examples 尚未导入或未启用。"
            return
        }
        var ready = 0
        for command in receipt.manifest.commands {
            if (try? await backend.launchReadiness(installationID: receipt.id, commandID: command.id)) == .ready { ready += 1 }
        }
        guard isCurrent(receipt) else { return }
        developerDiagnostic = "\(ready) / \(receipt.manifest.commands.count) 条示例命令可运行。"
    }

    private let runtimeConfiguration = Bundle.main.url(
        forResource: "ExtensionBuild", withExtension: "json"
    ).flatMap { try? Data(contentsOf: $0) }.flatMap {
        try? JSONDecoder().decode(MacOSBuildProfile.Configuration.self, from: $0)
    }
    func canReplaceMissingPreview(_ error: Error, creating: Bool) -> Bool {
        MacOSBuildProfile.canReplaceMissingPreview(error, storage: runtimeConfiguration?.storage, creating: creating)
    }

    var profilePreferenceKey: String {
        #if KEYLANE_LOCAL_STORE_TEST
        // Keep trial receipts separate from the enrolled daily helper recipe.
        return "extensionStore.localCatalogTrialProfile.v1"
        #else
        runtimeConfiguration?.storage == "legacy-login-keychain-preview-v1"
            ? "extensionStore.activeMacOSPreviewProfile"
            : "extensionStore.activeMacOSProfile"
        #endif
    }
    var canConfigure: Bool { runtimeConfiguration?.runHelperSHA256 != nil && !configuring && !backendReady }
    @Published fileprivate private(set) var pendingInstallations: Set<String> = [] {
        didSet { cancelUpdateCheck() }
    }
    @Published private(set) var inventoryStatus: String? {
        didSet { cancelUpdateCheck() }
    }
    @Published private var presentation = RaycastStorePresentationState()
    var readinessMessages: [String: String] { presentation.readinessMessages }
    @Published fileprivate private(set) var installed: [String: RaycastStoreInstallation] = [:] {
        didSet { cancelUpdateCheck() }
    }
    private typealias MCPDeclaration = MacOSReviewedDesktopAction.Creation.MCPServerDeclaration
    private struct SavedMCPDeclaration: Codable, Identifiable {
        let id: UUID
        let slug: String
        let revision: String
        let commandID: String
        let declaration: MCPDeclaration
    }
    private static let mcpDeclarationsKey = "extensionStore.savedMCPDeclarations.v1"
    @Published private var savedMCPDeclarations = ExtensionStoreController.readMCPDeclarations()

    @Published private var savingAIRequestAuthorization: String?
    @Published private var aiRequestAuthorizationError: String?
    @Published private var savingToolAuthorization: String?
    @Published private var toolAuthorizationError: String?
    private var toolAuthorizationRevision: UInt64 = 0
    @Published private var diagnosticsByInstallation: [UUID: [MacOSNoViewCapabilities.Diagnostic]] = [:]

    @MainActor func recordDiagnostics(installationID: String, generation: UInt64,
                                     samples: [MacOSNoViewCapabilities.Diagnostic]) {
        guard let id = UUID(uuidString: installationID), let receipt = installed.values.first(where: { $0.id == id }),
              receipt.enabled, receipt.generation == generation else { return }
        diagnosticsByInstallation[id] = Array((diagnosticsByInstallation[id, default: []] + samples).suffix(16))
    }

    func diagnostics(_ slug: String) -> [MacOSNoViewCapabilities.Diagnostic] {
        installed[slug].flatMap { diagnosticsByInstallation[$0.id] } ?? []
    }

    let metadataUpdates = PassthroughSubject<UUID, Never>()
    private var commandMetadata: [String: (installationID: String, generation: UInt64, subtitle: String)] = [:]

    func extensionLink(_ url: URL) -> MacOSReviewedCommandLifecycle.Link.Destination? {
        MacOSReviewedCommandLifecycle.Link.destination(url, installedIDs:
            installed.values.flatMap { $0.manifest.commands.map(\.id) })
    }

    func activeInstallation(commandID: String, id: String? = nil, generation: UInt64? = nil) -> RaycastStoreInstallation? {
        installed.values.first { installation in
            installation.enabled && (id == nil || id == installation.id.uuidString) &&
              (generation == nil || generation == installation.generation) &&
              installation.manifest.commands.contains { $0.id == commandID && installation.allowsCommand($0) }
        }
    }

    func launchTarget(_ launch: MacOSReviewedCommandLifecycle.Launch, source: String) -> String? {
        launch.target(source: source, candidates: installed.values.filter { !$0.pendingOperation && $0.enabled }.flatMap { item in
            item.manifest.commands.filter { item.allowsCommand($0) }.map(\.id)
        })
    }

    func recordMetadata(installationID: String, generation: UInt64, commandID: String, metadata: MacOSReviewedCommandLifecycle.Metadata) {
        guard let installation = activeInstallation(commandID: commandID, id: installationID, generation: generation),
              metadataSubtitle(commandID, installation: installation) != metadata.subtitle else { return }
        if let subtitle = metadata.subtitle { commandMetadata[commandID] = (installationID, generation, subtitle) }
        else { commandMetadata.removeValue(forKey: commandID) }
        metadataUpdates.send(installation.id)
    }

    func discardMetadata(installationID: UUID) {
        commandMetadata = commandMetadata.filter { $0.value.installationID != installationID.uuidString }
    }

    func metadataSubtitle(_ command: String, installation: RaycastStoreInstallation) -> String? {
        guard let value = commandMetadata[command], value.installationID == installation.id.uuidString,
              value.generation == installation.generation else { return nil }
        return value.subtitle
    }

    var launcherModules: [UUID: (generation: UInt64, installed: Bool)] = [:]

    @MainActor func attach(_ backend: RaycastStoreInstallCoordinator) {
        #if KEYLANE_LOCAL_STORE_TEST
        if self.backend !== backend { stopTrial() }
        #endif
        runtimePreference.setPaused(false)
        self.backend = backend
        installer = RaycastStoreInstaller(backend: backend)
        configurationError = nil
        canReplaceIncompatibleProfile = false
    }

    @MainActor func showPreferences(installationID: String, generation: UInt64, commandID: String?, model: Model) {
        guard let receipt = installed.values.first(where: {
            $0.id.uuidString == installationID && $0.generation == generation && $0.enabled
        }) else { return }
        if let commandID, !receipt.manifest.commands.contains(where: { $0.id == commandID }) { return }
        focusedPreferences = commandID
        model.openSettings(page: Self.settingsID(receipt.id))
    }

    static func settingsID(_ id: UUID) -> String { "store:" + id.uuidString }

    func isCurrent(_ receipt: RaycastStoreInstallation) -> Bool {
        let current = installed[receipt.source.slug]
        return current?.id == receipt.id && current?.generation == receipt.generation && current?.enabled == receipt.enabled
    }

    // Menu images outlive an invocation, so gate them on the current receipt
    // and on any in-progress installation mutation, not the retired run ticket.
    static func menuArtworkAllowed(_ receipt: RaycastStoreInstallation,
                                   installed: [String: RaycastStoreInstallation], pending: Set<String>) -> Bool {
        guard !pending.contains(receipt.source.slug), let current = installed[receipt.source.slug] else { return false }
        return receipt.enabled && !receipt.pendingOperation && current.enabled && !current.pendingOperation &&
            current.id == receipt.id && current.generation == receipt.generation
    }

    func menuArtworkAllowed(_ receipt: RaycastStoreInstallation) -> Bool {
        inventoryStatus == nil && Self.menuArtworkAllowed(receipt, installed: installed, pending: pendingInstallations)
    }

    static func menuArtworkAvailability(_ receipt: RaycastStoreInstallation,
                                       installed: AnyPublisher<[String: RaycastStoreInstallation], Never>,
                                       pending: AnyPublisher<Set<String>, Never>,
                                       inventory: AnyPublisher<String?, Never> = Just(nil).eraseToAnyPublisher()) -> AnyPublisher<Bool, Never> {
        Publishers.CombineLatest3(installed, pending, inventory)
            .map { installed, pending, status in status == nil && Self.menuArtworkAllowed(receipt, installed: installed, pending: pending) }
            .removeDuplicates().eraseToAnyPublisher()
    }

    func menuArtworkAvailability(_ receipt: RaycastStoreInstallation) -> AnyPublisher<Bool, Never> {
        Self.menuArtworkAvailability(receipt, installed: $installed.eraseToAnyPublisher(),
                                     pending: $pendingInstallations.eraseToAnyPublisher(),
                                     inventory: $inventoryStatus.eraseToAnyPublisher())
    }

    @MainActor func settingsPage(for receipt: RaycastStoreInstallation, commands: [LauncherModule.Command],
                                 model: Model) -> LauncherSettingsPage {
        let id = Self.settingsID(receipt.id)
        let slug = receipt.source.slug
        let item = SettingsItem(id: id, page: id, title: receipt.manifest.title,
                                keywords: ([slug] + commands.map { $0.declaration.title }).joined(separator: " "))
        let toggle = Binding(get: { self.installed[slug]?.enabled == true }, set: { enabled in
            Task { @MainActor in
                guard self.isCurrent(receipt), enabled != receipt.enabled else { return }
                await self.mutate(receipt.source, operation: .toggle(enabled))
            }
        })
        return LauncherSettingsPage(id: id, title: receipt.manifest.title, symbol: "puzzlepiece.extension",
            subtitle: receipt.manifest.description ?? "", order: 10000, items: [item],
            titlebar: .init(title: "启用扩展", enabled: toggle, updates: $installed.map { $0[slug]?.enabled == true }
                .removeDuplicates().eraseToAnyPublisher()), sidebarGroup: .installedExtension) { [weak model] in
            guard let model else { return AnyView(EmptyView()) }
            return AnyView(InstalledExtensionSettings(store: self, model: model, slug: slug,
                                                      commands: commands, receipt: receipt).settingsAnchor(item))
        }
    }

    @MainActor func defaultOffBinding(_ receipt: RaycastStoreInstallation,
                                       command: RaycastExtensionManifest.Command) -> Binding<Bool> {
        let slug = receipt.source.slug
        return Binding(get: {
            guard let current = self.installed[slug], current.id == receipt.id else { return false }
            return current.enabledDefaultOffCommands.contains(command.id)
        }, set: { value in
            Task { @MainActor in
                guard let current = self.installed[slug], current.id == receipt.id, current.enabled,
                      current.canOptIn(command), current.enabledDefaultOffCommands.contains(command.id) != value else { return }
                await self.mutate(current.source, operation: .toggleCommand(current, command.id, value))
            }
        })
    }

    func preferencesView(_ slug: String) -> AnyView? {
        guard let receipt = installed[slug] else { return nil }
        let manifest = receipt.manifest
        guard !manifest.preferences.isEmpty || manifest.commands.contains(where: { !$0.preferences.isEmpty }) else { return nil }
        guard let persistence = backend else {
            return AnyView(Text("扩展包含配置项，但安全偏好存储尚未接入；需要配置的命令不可运行。")
                .font(.caption).foregroundStyle(.secondary))
        }
        let callback = { Task { @MainActor in await self.refreshReadiness(slug) }; return () }
        return AnyView(VStack(alignment: .leading, spacing: 12) {
            if !manifest.preferences.isEmpty {
                if let schema = try? RaycastStorePreferenceSchema(manifest: manifest) {
                    let form = ExtensionStorePreferencesView(installationID: receipt.id, generation: receipt.generation,
                        schema: schema, persistence: persistence, onSaved: callback)
                        .id(receipt.id.uuidString + "/" + String(receipt.generation) + "/global")
                    form
                } else { Text("扩展配置结构无效，无法编辑。") }
            }
            ForEach(manifest.commands.filter {
                !$0.preferences.isEmpty
            }, id: \.id) { command in
                if let schema = try? RaycastStorePreferenceSchema(manifest: manifest, commandID: command.id) {
                    let form = ExtensionStorePreferencesView(installationID: receipt.id, generation: receipt.generation,
                        schema: schema, persistence: persistence, onSaved: callback)
                        .id(receipt.id.uuidString + "/" + String(receipt.generation) + "/" + command.id)
                    if self.focusedPreferences == command.id { form }
                    else { DisclosureGroup("配置：" + command.title) { form } }
                } else { Text("命令配置结构无效，无法编辑。") }
            }
        })
    }

    private static func readMCPDeclarations() -> [SavedMCPDeclaration]? {
        guard let data = UserDefaults.standard.data(forKey: mcpDeclarationsKey) else { return [] }
        guard data.count <= 512 * 1024 else { return nil }
        return try? JSONDecoder().decode([SavedMCPDeclaration].self, from: data)
    }

    @MainActor private func storeMCPDeclarations(_ entries: [SavedMCPDeclaration]) -> Bool {
        guard entries.count <= 64, let data = try? JSONEncoder().encode(entries), data.count <= 512 * 1024 else { return false }
        UserDefaults.standard.set(data, forKey: Self.mcpDeclarationsKey)
        savedMCPDeclarations = entries
        return true
    }

    @MainActor func registerMCPDeclaration(_ declaration: MacOSReviewedDesktopAction.Creation.MCPServerDeclaration,
                                           installation: RaycastStoreInstallation, commandID: String) -> Bool {
        let slug = installation.source.slug
        guard inventoryStatus == nil, !pendingInstallations.contains(slug),
              let current = installed[slug], current.enabled, current.id == installation.id,
              current.generation == installation.generation, current.source == installation.source,
              current.manifest.commands.contains(where: { $0.id == commandID && $0.mode == .view && !$0.disabledByDefault }),
              var entries = savedMCPDeclarations else { return false }
        if entries.contains(where: { $0.slug == slug && $0.declaration.endpoint == declaration.endpoint }) {
            return true
        }
        entries.append(.init(id: UUID(), slug: slug, revision: current.source.revision,
                             commandID: commandID, declaration: declaration))
        return storeMCPDeclarations(entries)
    }

    @MainActor func mcpDeclarationsView(_ slug: String) -> AnyView? {
        let entries = savedMCPDeclarations?.filter { $0.slug == slug } ?? []
        guard !entries.isEmpty else { return nil }
        return AnyView(DisclosureGroup("已登记的 MCP 服务") {
            ForEach(entries) { entry in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.declaration.name)
                        Text(entry.declaration.endpoint.absoluteString).font(.caption).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        if let description = entry.declaration.description, !description.isEmpty {
                            Text(description).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("移除", role: .destructive) {
                        guard let entries = self.savedMCPDeclarations else { return }
                        _ = self.storeMCPDeclarations(entries.filter { $0.id != entry.id })
                    }
                }
            }
        })
    }

    @MainActor func makeAIRequest(installation: RaycastStoreInstallation, command: RaycastExtensionManifest.Command,
                                  configuration: AIConfiguration, runtime: AIRuntime,
                                  broker: AIToolApprovalBroker) -> AIReviewedExtensionRequest? {
        let slug = installation.source.slug
        guard let backend, let current = installed[slug], current.id == installation.id,
              current.generation == installation.generation, current.enabled, inventoryStatus == nil,
              !pendingInstallations.contains(slug), savingAIRequestAuthorization != slug,
              let authorization = current.aiRequestAuthorizations[command.id] else { return nil }
        let changes = Publishers.CombineLatest4($installed, $pendingInstallations, $inventoryStatus, $savingAIRequestAuthorization)
            .map { records, pending, status, saving in
                guard status == nil, !pending.contains(slug), saving != slug, let latest = records[slug],
                      latest.enabled, latest.id == current.id, latest.generation == current.generation,
                      latest.reviewedAICommands.contains(command.id) else { return false }
                return latest.aiRequestAuthorizations[command.id] == authorization
            }.removeDuplicates().eraseToAnyPublisher()
        return AIReviewedExtensionRequest(configuration: configuration, selection: .authorized(authorization),
            extensionTitle: current.manifest.title, commandTitle: command.title, broker: broker, runtime: runtime,
            authorization: changes, verifyAuthorization: {
                await backend.isAIRequestCurrent(current, commandID: command.id, authorization: authorization)
            }, readKey: { try AIConfiguration.key(for: $0) })
    }

    @MainActor func aiRequestAuthorizationView(_ slug: String, configuration: AIConfiguration) -> AnyView? {
        guard let installation = installed[slug], let backend, installation.enabled, inventoryStatus == nil,
              !installation.reviewedAICommands.isEmpty else { return nil }
        return AnyView(ExtensionAIRequestSettings(configuration: configuration, installation: installation,
            disabled: savingAIRequestAuthorization != nil || pendingInstallations.contains(slug), error: aiRequestAuthorizationError) { command, modelID, selector in
                guard self.savingAIRequestAuthorization == nil, !self.pendingInstallations.contains(slug) else { return }
                if let modelID {
                    guard configuration.state.enabled, configuration.state.connections.contains(where: {
                        $0.id == modelID && AIReviewedExtensionRequest.isSelectable($0)
                    }) else { return }
                }
                self.savingAIRequestAuthorization = slug
                self.aiRequestAuthorizationError = nil
                Task { @MainActor in
                    defer { self.savingAIRequestAuthorization = nil }
                    do {
                        let receipt = try await backend.setAIRequestAuthorization(installation, commandID: command,
                                                                                  connectionID: modelID, modelSelector: selector)
                        if self.backend === backend, self.installed[slug]?.id == receipt.id,
                           self.installed[slug]?.generation == receipt.generation { self.installed[slug] = receipt }
                    } catch {
                        self.aiRequestAuthorizationError = "未能保存 AI 请求授权，请重试。"
                        await self.restoreInstalled()
                    }
                }
            })
    }

    @MainActor func aiToolRegistrations(configuration: AIConfiguration, runtime: AIRuntime) -> [AIToolRegistration] {
        guard let backend, inventoryStatus == nil else { return [] }
        return AIReviewedExtensionTool.installedRegistrations(Array(installed.values), backend: backend,
                                                             configuration: configuration, runtime: runtime) { [weak self] installation, tool in
            guard let self, self.backend === backend, self.inventoryStatus == nil,
                  self.savingToolAuthorization != installation.id.uuidString + "/" + tool.name,
                  !self.pendingInstallations.contains(installation.source.slug),
                  let current = self.installed[installation.source.slug], current.id == installation.id,
                  current.generation == installation.generation, current.enabled else { return false }
            return current.tools.contains { $0.name == tool.name && $0.authorization == tool.authorization }
        }
    }

    @MainActor func toolAuthorizationView(_ slug: String) -> AnyView? {
        guard let installation = installed[slug], let backend, installation.enabled, !installation.tools.isEmpty else { return nil }
        return AnyView(DisclosureGroup("AI 扩展工具") {
            Text("启用后，AI 对话可发现这个工具。每次执行和向所选模型交付结果仍须确认。更新会关闭授权。")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(installation.tools, id: \.name) { tool in
                Toggle(tool.title, isOn: Binding(get: { tool.authorization != nil }, set: { granted in
                    guard self.savingToolAuthorization == nil, !self.pendingInstallations.contains(slug) else { return }
                    self.savingToolAuthorization = installation.id.uuidString + "/" + tool.name
                    self.toolAuthorizationRevision &+= 1
                    self.toolAuthorizationError = nil
                    Task { @MainActor in
                        do {
                            let receipt = try await backend.setToolAuthorization(installation, name: tool.name, granted: granted)
                            if self.backend === backend, self.installed[slug]?.id == receipt.id,
                               self.installed[slug]?.generation == receipt.generation { self.installed[slug] = receipt }
                            self.savingToolAuthorization = nil
                        } catch {
                            self.toolAuthorizationError = "未能确认工具授权，请刷新安装记录后重试。"
                            self.savingToolAuthorization = nil
                            await self.restoreInstalled()
                        }
                    }
                })).disabled(self.savingToolAuthorization != nil || self.pendingInstallations.contains(slug))
            }
            if let error = self.toolAuthorizationError { Text(error).font(.caption).foregroundStyle(.secondary) }
        })
    }

    func operationMessage(_ slug: String) -> String? { presentation.installationMessages[slug] }

    func isInstalled(_ slug: String) -> Bool { installed[slug] != nil }
    func installedCommandNames(_ slug: String) -> Set<String>? {
        installed[slug].map { Set($0.manifest.commands.map(\.name)) }
    }

    private func catalogAdmission(_ source: RaycastStoreSource) -> RaycastStorePresentationState.CatalogAdmission {
        RaycastStorePresentationState.catalogAdmission(source: source, supportsMacOS: metadata[source.slug]?.supportsMacOS, catalog: index)
    }

    func canInstall(_ slug: String) -> Bool {
        guard let source = source(slug), catalogAdmission(source).permitsAttempt else { return false }
        return true
    }

    func installationStatus(_ slug: String) -> String? {
        #if KEYLANE_LOCAL_STORE_TEST
        if installed[slug] == nil, !pendingInstallations.contains(slug), let message = packageStatus[slug] {
            return message
        }
        #endif
        if let message = presentation.installationMessages[slug] { return message }
        if let receipt = installed[slug] { return receipt.enabled ? "已安装并启用" : "已安装，已停用" }
        guard let source = source(slug) else { return nil }
        switch catalogAdmission(source) {
        case .unsupportedPlatform: return "此扩展不支持 macOS。"
        case .browseOnly: return "暂不支持安装"
        case .testAttempt: return "本地测试 · 可尝试安装，兼容性未验证"
        case .reviewed(let commands, let tools):
            let parts = [commands > 0 ? "\(commands) 条命令" : nil, tools > 0 ? "\(tools) 个 AI 工具" : nil].compactMap { $0 }
            return "可安装 · " + parts.joined(separator: "、")
        }
    }

    @MainActor private func reviewPendingUpdate(_ receipt: RaycastStoreInstallation) async {
        let slug = receipt.source.slug
        guard let backend, receipt.pendingOperation, isCurrent(receipt) else { return }
        let target = try? await backend.pendingUpdateSource(replacing: receipt)
        guard self.backend === backend, isCurrent(receipt), !pendingInstallations.contains(slug),
              detail == slug || (detail == nil && selection == slug) else { return }
        guard let target else {
            presentation.installationMessages[slug] = "没有可安全继续的更新，请核对安装记录。"
            return
        }
        let alert = NSAlert()
        alert.messageText = "继续更新“" + slug + "”？"
        alert.informativeText = "仅完成上次中断的版本 " + target.revision.prefix(10) + "。不会下载其他版本。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "继续更新")
        guard alert.runModal() == .alertSecondButtonReturn, self.backend === backend, isCurrent(receipt) else { return }
        await mutate(target, operation: .reviewedUpdate(receipt))
    }

    struct InstallIntent {
        let source: RaycastStoreSource
        let actionID: String
    }
    fileprivate let enableForInstall = PassthroughSubject<InstallIntent, Never>()

    @MainActor fileprivate func resumeInstall(_ intent: InstallIntent) {
        let slug = intent.source.slug
        guard backendReady, (detail ?? selection) == slug, source(slug) == intent.source, installed[slug] == nil,
              let action = installationActions(slug).first(where: { $0.id == intent.actionID }) else { return }
        _ = action.invoke()
    }

    func installationActions(_ slug: String) -> [LauncherAction] {
        guard let source = source(slug) else { return [] }
        let available = backendReady && !configuring && !pendingInstallations.contains(slug)
        if presentation.needsReconciliation.contains(slug) {
            return [.init(id: "store-reconcile", title: "核对安装记录", icon: "arrow.clockwise", enabled: available) {
                Task { @MainActor in await self.mutate(source, operation: .reconcile) }
            }]
        }
        if let receipt = installed[slug] {
            let commands: [LauncherAction] = receipt.manifest.commands.map { command in
                let reviewed = receipt.argumentEntry(command.id)
                return .init(id: "store-run-" + command.name, title: command.title, icon: "play",
                      enabled: available && receipt.enabled && (NSApp.delegate as? Delegate)?.model.launcherModules?.isRegisteredCommandEnabled(.init(rawValue: command.id)) == true
                        && presentation.launchReady.contains(receipt.id.uuidString + "/" + command.id)) {
                    let run: ([String]) -> Void = { values in
                        guard self.isCurrent(receipt),
                              reviewed?.promptsForLocalText != true || reviewed?.namedArguments(values) != nil,
                              self.model?.runCommand(.init(rawValue: command.id),
                            origin: .menu, arguments: values) == true else {
                            self.presentation.installationMessages[slug] = "扩展命令未能启动，请检查参数和安装状态。"
                            return
                        }
                        self.presentation.installationMessages[slug] = nil
                    }
                    if let reviewed, reviewed.promptsForLocalText || reviewed.argumentCount.lowerBound > 0 || !reviewed.argumentChoices.isEmpty {
                        self.commandFormRequests.send(.init(title: command.title,
                            singleValueLabel: reviewed.argumentNames.count == 1 ? reviewed.argumentLabel : nil,
                            allowsEmptyValue: reviewed.promptsForLocalText && reviewed.argumentIsOptional,
                            argumentHint: reviewed.localArgumentHint ?? reviewed.argumentNames.joined(separator: " "), choices: reviewed.argumentChoices, submit: run))
                    } else { run([]) }
                }
            }
            let refresh: [LauncherAction] = receipt.pendingOperation ? [
                .init(id: "store-resume-update", title: "核对中断的更新", icon: "arrow.clockwise", enabled: available) {
                    Task { @MainActor in await self.reviewPendingUpdate(receipt) }
                }
            ] : MacOSReviewedStoreUpdates.additions(receipt).isEmpty ? [] : [
                .init(id: "store-refresh-reviewed-commands", title: "更新此版本的命令", icon: "arrow.trianglehead.clockwise", enabled: available) {
                    guard self.isCurrent(receipt) else { return }
                    let alert = NSAlert()
                    alert.messageText = "更新“" + receipt.manifest.title + "”的命令？"
                    alert.informativeText = slug == "json-format"
                        ? "加入此版本新增审核的 JSON 格式化命令。默认复制结果，可在命令设置中开启自动粘贴。原命令、设置和已保存的文本保留。"
                        : slug == "dice-and-coin"
                        ? "新增自定义骰子。安装后默认关闭，可在扩展设置逐条启用并填写整数范围。原有抛硬币和六面骰不变。"
                        : "加入当前版本新增审核的命令。历史页可读取、复制、删除或清空此扩展自己的历史。原命令、设置和历史保留。"
                    alert.addButton(withTitle: "更新")
                    alert.addButton(withTitle: "取消")
                    guard alert.runModal() == .alertFirstButtonReturn else { return }
                    Task { @MainActor in await self.mutate(source, operation: .reviewedUpdate(receipt)) }
                }
            ]
            return commands + [.init(id: "store-settings", title: "配置扩展", icon: "gearshape", shortcut: .init(",", modifiers: [.option, .command])) {
                guard self.isCurrent(receipt) else { return }
                self.focusedPreferences = nil
                (NSApp.delegate as? Delegate)?.model.openSettings(page: Self.settingsID(receipt.id))
            }] + refresh + [
                .init(id: "store-uninstall", title: "卸载扩展", icon: "trash", shortcut: .init("x", modifiers: .control),
                      enabled: available, destructive: true) {
                    guard self.isCurrent(receipt) else { return }
                    let alert = NSAlert()
                    alert.informativeText = "将删除此扩展的偏好、缓存、存储及命令设置，包括别名、快捷键、收藏和搜索排序记录。"
                    alert.messageText = "卸载“" + receipt.manifest.title + "”？"
                    alert.addButton(withTitle: "取消")
                    alert.addButton(withTitle: "卸载")
                    guard alert.runModal() == .alertSecondButtonReturn, self.isCurrent(receipt) else { return }
                    Task { @MainActor in await self.mutate(source, operation: .uninstall) }
                }
            ]
        }
        let admission = catalogAdmission(source)
        guard admission.permitsAttempt else { return [] }
        var choices: [LauncherAction] = [.init(id: "store-install", title: admission == .testAttempt ? "尝试安装扩展" : "安装扩展", icon: "arrow.down.circle", enabled: available) {
            MainActor.assumeIsolated { self.startStoreInstall(source) }
        }]
        #if KEYLANE_LOCAL_STORE_TEST
        if admission == .testAttempt, source.slug != MacOSLocalTrialSource.vscode.slug {
            let owner = metadata[slug]?.owner ?? metadata[slug]?.author
            choices[0] = .init(id: "store-install", title: "安装官方预构建包", icon: "shippingbox", enabled: available) {
                MainActor.assumeIsolated {
                    self.startStoreInstall(source, preparation: .init(alternative: .official(owner: owner)))
                }
            }
            choices.append(.init(id: "store-pinned", title: "从固定源码安装", icon: "arrow.down.circle", enabled: available) {
                MainActor.assumeIsolated { self.startStoreInstall(source) }
            })
            choices.append(.init(id: "store-build", title: "用本机包管理器构建并安装…", icon: "hammer", enabled: available) {
                MainActor.assumeIsolated { self.chooseBuildTool(source) }
            })
        }
        choices.append(.init(id: "store-prebuilt", title: "下载官方预构建包到本地扩展", icon: "shippingbox",
                             enabled: packageDownload == nil && !pendingInstallations.contains(slug)) {
            Task { @MainActor in self.downloadPackage(source) }
        })
        #endif
        if canConfigure && !canReplaceIncompatibleProfile && !pendingInstallations.contains(slug) {
            for index in choices.indices where choices[index].id != "store-prebuilt" {
                let intent = InstallIntent(source: source, actionID: choices[index].id)
                choices[index].enabled = true
                choices[index].perform = { [weak self] in self?.enableForInstall.send(intent) }
            }
        }
        return choices
    }

    #if KEYLANE_LOCAL_STORE_TEST
    @MainActor func buildGitHub(_ input: String) async -> String {
        guard developerMode, backendReady else { return "请先启用开发者模式和扩展运行服务。" }
        do {
            let github = try TrialGitHubProject(input)
            let snapshot = try await github.resolve(RaycastPublicCatalog())
            let source = snapshot.source
            try Task.checkCancellation()
            guard developerMode, installed[source.slug] == nil, !pendingInstallations.contains(source.slug),
                  index?.slugs.contains(source.slug) != true else { return "已安装该来源或该来源不可用。" }
            guard let tool = selectedTool(github.label, source: source) else { return "已取消构建。" }
            try Task.checkCancellation()
            let preparation = StoreInstallPreparation(alternative: .build(tool, github: github, snapshot: snapshot))
            let ok = await StoreInstallPreparation.$current.withValue(preparation) {
                await mutate(source, operation: .installGitHub)
            }
            return ok ? "已安装 " + github.label : presentation.installationMessages[source.slug] ?? "构建或安装失败。"
        } catch is CancellationError { return "已取消构建。" }
        catch { return "请检查 GitHub 地址、版本、扩展目录和网络连接。" }
    }

    @MainActor private func chooseBuildTool(_ requested: RaycastStoreSource) {
        guard let tool = selectedTool("raycast/extensions/extensions/" + requested.slug, source: requested),
              source(requested.slug) == requested, catalogAdmission(requested) == .testAttempt,
              installed[requested.slug] == nil else { return }
        startStoreInstall(requested, preparation: .init(alternative: .build(tool)))
    }

    @MainActor private func selectedTool(_ location: String, source requested: RaycastStoreSource) -> TrialBuildTool? {
        let tools = TrialBuildTool.available()
        let alert = NSAlert()
        guard let first = tools.first else {
            alert.messageText = "未找到可用的包管理器"
            alert.informativeText = "请安装 Node.js 和 pnpm、Bun、Yarn 或 npm。"
            alert.runModal()
            return nil
        }
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 260, height: 28))
        popup.addItems(withTitles: ["自动（" + first.rawValue + "）"] + tools.map { $0.rawValue })
        alert.accessoryView = popup
        alert.messageText = "在此 Mac 上构建 “" + location + "”？"
        alert.informativeText = "固定提交 @" + String(requested.revision.prefix(10)) +
            "。将在临时目录安装依赖并运行 ray build 或项目的 build 脚本。仓库代码可访问你的文件和网络，请仅构建信任的项目。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "构建并安装")
        guard alert.runModal() == .alertSecondButtonReturn else { return nil }
        return popup.indexOfSelectedItem > 0 ? tools[popup.indexOfSelectedItem - 1] : first
    }

    @MainActor private func downloadPackage(_ requested: RaycastStoreSource) {
        let slug = requested.slug
        guard packageDownload == nil, !prebuiltInbox.busy, installed[slug] == nil,
              !pendingInstallations.contains(slug), source(slug) == requested,
              catalogAdmission(requested).permitsAttempt else { return }
        let owner = metadata[slug]?.owner ?? metadata[slug]?.author
        packageStatus[slug] = "正在下载预构建包…"
        packageDownload = Task { @MainActor in
            defer { packageDownload = nil }
            do {
                _ = try await prebuiltInbox.download(slug: slug, owner: owner)
                packageStatus[slug] = "已下载，未启用。请前往设置 → 开发者 → 本地扩展试用。"
                (NSApp.delegate as? Delegate)?.showLauncherFeedback("预构建包已下载到本地扩展", style: .success)
            } catch is CancellationError {
                packageStatus[slug] = nil
            } catch {
                let reason = (error as? LocalizedError)?.errorDescription ?? "下载失败、包无效或已有同名扩展。"
                packageStatus[slug] = reason
                (NSApp.delegate as? Delegate)?.showLauncherFeedback(reason, style: .failure)
            }
        }
    }
    #endif

    @MainActor private var storeInstalls: [String: (StoreInstallPreparation, Task<Void, Never>)] = [:]

    @MainActor private func startStoreInstall(_ source: RaycastStoreSource, preparation: StoreInstallPreparation = .init()) {
        guard storeInstalls[source.slug] == nil else { return }
        #if KEYLANE_LOCAL_STORE_TEST
        packageStatus[source.slug] = nil
        #endif
        let task = Task { @MainActor in
            defer { storeInstalls.removeValue(forKey: source.slug) }
            await StoreInstallPreparation.$current.withValue(preparation) {
                _ = await mutate(source, operation: .install)
            }
        }
        storeInstalls[source.slug] = (preparation, task)
    }

    @MainActor func cancelStoreInstallPreparations() {
        #if KEYLANE_LOCAL_STORE_TEST
        packageDownload?.cancel()
        #endif
        leaveUpdateList()
        for (preparation, task) in Array(storeInstalls.values) where preparation.requestCancellation() {
            task.cancel()
        }
    }

    private enum Mutation {
        #if KEYLANE_LOCAL_STORE_TEST
        case installGitHub
        #endif
        case install, installDeveloperExamples, reviewedUpdate(RaycastStoreInstallation), toggle(Bool), uninstall, reconcile
        case toggleCommand(RaycastStoreInstallation, String, Bool)
    }

    @MainActor private var commandCleanup: ExtensionCommandCleanup {
        let key = profilePreferenceKey
        return .init(defaults: .standard, profile: key + "." + (UserDefaults.standard.string(forKey: key) ?? ""))
    }

    @MainActor private func finishCommandCleanup() {
        guard let model else { return }
        let live = Set(installed.values.flatMap { $0.manifest.commands.map(\.id) })
        commandCleanup.replay(keeping: live) { ids in
            background.forget(ids)
            searchVisibility.setShown(true, ids: ids)
            return model.forgetUninstalledCommands(ids)
        }
    }

    @discardableResult @MainActor private func mutate(_ source: RaycastStoreSource, operation: Mutation) async -> Bool {
        guard backendReady, pendingInstallations.insert(source.slug).inserted else { return false }
        let installer = self.installer
        defer {
            pendingInstallations.remove(source.slug)
            if pendingInstallations.isEmpty, self.installer === installer, inventoryStatus == nil,
               presentation.needsReconciliation.isEmpty { finishCommandCleanup() }
        }
        if source == MacOSReviewedDeveloperExamples.source { developerDiagnostic = nil }
        let previous = installed[source.slug]
        if let previous {
            switch operation {
            case .uninstall, .reviewedUpdate, .reconcile: commandCleanup.stage(previous)
            default: break
            }
        }
        let previousID = installed[source.slug]?.id
        presentation.invalidateReadiness(installationID: previousID, slug: source.slug)
        presentation.installationMessages[source.slug] = "正在处理…"
        do {
            switch operation {
            case .install:
                guard catalogAdmission(source).permitsAttempt else {
                    throw RaycastStoreInstaller.Failure.noRunnableCommands
                }
                _ = try await installer.prepareAndInstall(source)
            #if KEYLANE_LOCAL_STORE_TEST
            case .installGitHub:
                guard developerMode, installed[source.slug] == nil,
                      case .build(_, .some, let snapshot?) = StoreInstallPreparation.current?.alternative,
                      snapshot.source == source else { throw RaycastStoreInstaller.Failure.invalidArtifact }
                _ = try await installer.prepareAndInstall(source)
            #endif
            case .installDeveloperExamples:
                guard developerMode, source == MacOSReviewedDeveloperExamples.source else {
                    throw RaycastStoreInstaller.Failure.noRunnableCommands
                }
                _ = try await installer.prepareAndInstall(source)
            case .reviewedUpdate(let receipt): _ = try await installer.prepareAndUpdate(source, replacing: receipt)
            case .toggle(let enabled): try await installer.setEnabled(slug: source.slug, enabled: enabled)
            case .toggleCommand(let receipt, let id, let enabled):
                try await installer.setDefaultOffCommand(receipt, commandID: id, enabled: enabled)
            case .uninstall: try await installer.uninstall(slug: source.slug)
            case .reconcile: try await installer.reconcile(slug: source.slug)
            }
            let state = await installer.state(for: source.slug)
            guard self.installer === installer else { return false }
            if case .installed(let receipt) = state {
                if let previous, previous.source != receipt.source { details.invalidate(source.slug) }
                installed[source.slug] = receipt
            }
            else {
                installed.removeValue(forKey: source.slug)
                if let previousID { diagnosticsByInstallation.removeValue(forKey: previousID) }
            }
            await (NSApp.delegate as? Delegate)?.updateMacOSExtensionModule(installed[source.slug], replacing: previousID)
            presentation.needsReconciliation.remove(source.slug)
            presentation.installationMessages.removeValue(forKey: source.slug)
            await refreshReadiness(source.slug)
            return self.installer === installer
        } catch {
            guard self.installer === installer else { return false }
            if let failure = error as? RaycastStoreInstaller.Failure,
               [.installationOutcomeUnknown, .operationOutcomeUnknown, .invalidReceipt, .existingDifferentRevision, .reconciliationFailed].contains(failure) {
                presentation.needsReconciliation.insert(source.slug)
            }
            // Do not display arbitrary build output, which may contain user secrets.
            presentation.installationMessages[source.slug] = (error as? RaycastStoreInstaller.Failure)?.errorDescription
                ?? "操作未确认完成，请检查安装服务。"
            return false
        }
    }

    var command: LauncherModule.Command {
        .init(declaration: .init(id: .init(rawValue: "keylane-extension-store"), title: "扩展商店",
                                 detail: "Keylane 工具 · 扩展商店", symbol: Self.symbol,
                                 keywords: ["扩展商店", "商店", "Raycast Store", "Extension Store"],
                                 destination: .page(Self.pageID), settingsPage: AppUtilitiesModule.settingsID))
    }

    func pages(model: Model) -> [LauncherPage] {
        self.model = model
        let width: CGFloat = 170
        let leaveStore: () -> Void = { [weak self, weak model] in
            guard let self, model?.pageID != Self.pageID, model?.pageID != Self.detailID else { return }
            MainActor.assumeIsolated { self.cancelStoreInstallPreparations() }
            self.closeDetail()
        }
        let directory = LauncherPage(
            id: Self.pageID, placeholder: "搜索商店扩展…", badge: ("Store", Self.symbol),
            contentPlacement: .underChrome, content: { AnyView(ExtensionStoreView(store: self)) },
            queryChanged: { self.setQuery($0) }, leave: leaveStore,
            back: { [weak model] in
                model?.pageID = .root
            },
            move: { self.move($0) }, submit: { self.submit() },
            returnBindings: .init(primary: .plain),
            actionSelectionID: { self.selection }, actionContextTitle: { self.selection.map(self.title) },
            primaryTitle: { self.detail.flatMap { self.primaryAction($0)?.title } ?? "查看详情" },
            primaryEnabled: { self.detail.map { self.primaryAction($0)?.enabled == true } ?? (self.selection != nil) },
            actions: { self.actions() },
            updates: objectWillChange.eraseToAnyPublisher(),
            enter: { _ in
                if self.detail != nil {
                    self.closeDetail()
                    return self.query
                }
                self.selected = nil
                self.category = "all"
                self.setQuery("")
                return ""
            },
            typeFilterWidth: width,
            typeFilter: { [weak model] open in
                AnyView(ResultTypeFilter(
                    selection: Binding(get: { self.category }, set: { self.setCategory($0) }),
                    options: Self.categories, open: open, navigation: model?.navigation ?? "arrows",
                    width: width, searchPlaceholder: "搜索分类…", emptyTitle: "没有匹配的分类", maximumVisibleRows: 6))
            }, actionShortcutsEnabled: true, actionMenuRowLimit: 5
        )
        let overview = LauncherPage(id: Self.detailID, placeholder: "", badge: ("扩展", "puzzlepiece.extension"),
            contentPlacement: .underChrome, content: { AnyView(ExtensionStoreView(store: self, showsDetail: true)) },
            leave: leaveStore, keepsStateWhenHidden: true, parent: Self.pageID, submit: { self.submit() }, returnBindings: .init(primary: .plain),
            actionSelectionID: { self.detail }, actionContextTitle: { self.detail.map(self.title) }, primaryTitle: { self.detail.flatMap { self.primaryAction($0)?.title } ?? "" },
            primaryEnabled: { self.detail.flatMap { self.primaryAction($0)?.enabled } == true }, actions: { self.actions() },
            updates: objectWillChange.eraseToAnyPublisher(), headerInput: .backOnly,
            badgeTitle: { self.detail.map(self.title) ?? "扩展" }, badgeArtwork: { self.detailIcon }, actionShortcutsEnabled: true, actionMenuRowLimit: 5)
        return [directory, overview]
    }

    @MainActor func restoreInstalled() async {
        guard let backend, pendingInstallations.isEmpty, savingToolAuthorization == nil else { return }
        let authorizationRevision = toolAuthorizationRevision
        presentation.launchReady.removeAll()
        do {
            let receipts = try await installer.refreshInstalled()
            guard self.backend === backend, pendingInstallations.isEmpty, savingToolAuthorization == nil,
                  toolAuthorizationRevision == authorizationRevision, !Task.isCancelled else { return }
            for receipt in receipts where source(receipt.source.slug)?.revision != receipt.source.revision {
                details.invalidate(receipt.source.slug)
            }
            installed = Dictionary(uniqueKeysWithValues: receipts.map { ($0.source.slug, $0) })
            presentation.inventoryRestored()
            finishCommandCleanup()
            inventoryStatus = nil
            if let detail { await refreshReadiness(detail) }
        } catch {
            guard self.backend === backend else { return }
            inventoryStatus = "无法刷新安装记录；保留上次已确认列表，运行入口暂不可用。"
        }
    }

    @MainActor func refreshReadiness(_ slug: String) async {
        guard let backend, let receipt = installed[slug], receipt.enabled else { return }
        var unavailable: [String] = []
        for command in receipt.manifest.commands {
            let key = receipt.id.uuidString + "/" + command.id
            presentation.launchReady.remove(key)
            guard receipt.allowsCommand(command) else { continue }
            let state = try? await installer.launchReadiness(slug: slug, commandID: command.id)
            guard self.backend === backend else { return }
            if state == .ready, installed[slug]?.id == receipt.id, installed[slug]?.generation == receipt.generation, installed[slug]?.enabled == true { presentation.launchReady.insert(key) }
            else {
                let reason: String
                switch state {
                case .preferencesRequired: reason = "需要填写配置"
                case .capabilityDenied: reason = "所需能力尚未获准"
                default: reason = "运行服务尚未就绪或无法确认"
                }
                unavailable.append(command.title + "：" + reason)
            }
        }
        if installed[slug]?.id == receipt.id && installed[slug]?.generation == receipt.generation {
            presentation.readinessMessages[slug] = unavailable.isEmpty ? nil : unavailable.joined(separator: "\n")
        }
    }

    fileprivate let rowIcons: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 128
        return cache
    }()

    private let listingCache: NSCache<NSString, RaycastPublicCatalog.Listing> = {
        let cache = NSCache<NSString, RaycastPublicCatalog.Listing>()
        cache.countLimit = 256
        return cache
    }()

    @MainActor fileprivate func listing(for slug: String, owner: String) async -> RaycastPublicCatalog.Listing? {
        guard let identity = RaycastPublicCatalog.ListingIdentity(owner: owner, name: slug) else { return nil }
        return await listing(identity: identity)
    }

    @MainActor fileprivate func listing(identity: RaycastPublicCatalog.ListingIdentity) async -> RaycastPublicCatalog.Listing? {
        let key = identity.cacheKey as NSString
        if let cached = listingCache.object(forKey: key) { return cached }
        // Rows leaving the viewport during a quick scroll never start a network request.
        guard (try? await Task.sleep(for: .milliseconds(120))) != nil,
              let listing = try? await catalog.listing(identity: identity), !Task.isCancelled else { return nil }
        listingCache.setObject(listing, forKey: key)
        return listing
    }

    // Display-only fallback for rows whose manifest has not been loaded yet.
    private static let categoryIndex: [String: Set<String>] = {
        guard let url = Bundle.main.url(forResource: "StoreCategories", withExtension: "tsv"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var result: [String: Set<String>] = [:]
        for line in text.split(separator: "\n") {
            let pair = line.split(separator: "\t", maxSplits: 1)
            if pair.count == 2 { result[String(pair[0])] = Set(pair[1].split(separator: ",").map(String.init)) }
        }
        return result
    }()

    private static let categories: [ResultFilterOption] = [
        .init(id: "__installed", title: "已安装", symbol: "checkmark.circle", keywords: ["Installed"], separatesFollowingGroup: true),
        .init(id: "all", title: "全部分类", symbol: "list.bullet.rectangle", keywords: ["All Categories"]),
        .init(id: "AI Extensions", title: "AI 扩展", symbol: "sparkles.rectangle.stack"),
        .init(id: "Applications", title: "应用程序", symbol: "macwindow"),
        .init(id: "Communication", title: "通讯", symbol: "megaphone", keywords: ["沟通", "通信"]),
        .init(id: "Data", title: "数据", symbol: "cpu"),
        .init(id: "Design Tools", title: "设计工具", symbol: "paintpalette"),
        .init(id: "Developer Tools", title: "开发者工具", symbol: "chevron.left.forwardslash.chevron.right", keywords: ["开发工具"]),
        .init(id: "Documentation", title: "文档", symbol: "book"),
        .init(id: "Finance", title: "金融", symbol: "banknote"),
        .init(id: "Fun", title: "娱乐", symbol: "gamecontroller"),
        .init(id: "Media", title: "媒体", symbol: "play.rectangle"),
        .init(id: "News", title: "新闻", symbol: "newspaper"),
        .init(id: "Other", title: "其他", symbol: "ellipsis.circle"),
        .init(id: "Productivity", title: "效率", symbol: "bolt", keywords: ["生产力"]),
        .init(id: "Security", title: "安全", symbol: "lock"),
        .init(id: "System", title: "系统", symbol: "gearshape"),
        .init(id: "Web", title: "网络", symbol: "globe")
    ]

    var categoryTitle: String {
        category == "all" ? "全部扩展" : Self.categories.first { $0.id == category }?.title ?? category
    }

    fileprivate func hasTools(_ slug: String) -> Bool {
        metadata[slug]?.tools?.isEmpty == false || Self.categoryIndex[slug]?.contains("AI Extensions") == true
    }

    private func matchesCategory(_ slug: String) -> Bool {
        switch category {
        case "all", "__installed": return true
        case "AI Extensions": return hasTools(slug)
        default: return metadata[slug]?.categories?.contains(category) ?? Self.categoryIndex[slug]?.contains(category) ?? false
        }
    }

    var results: [String] {
        let reviewed = runtimeConfiguration?.runHelperSHA256 == nil ? [] :
            MacOSReviewedRaycastCommand.entries.map(\.slug) + MacOSReviewedStoreTool.production.map(\.source.slug)
        let names = category == "__installed" ? installed.keys.sorted()
            : Set((index?.slugs ?? []) + installed.keys + reviewed).sorted()
        return names.filter { slug in
            guard slug != MacOSReviewedDeveloperExamples.slug else { return false }
            guard matchesCategory(slug) else { return false }
            guard !query.isEmpty else { return true }
            return RaycastStorePresentationState.matchesSearch(query, slug: slug, title: title(slug),
                details: metadata[slug], installed: installed[slug]?.manifest)
        }
    }

    var selection: String? {
        selection(in: results)
    }

    func selection(in results: [String]) -> String? {
        if let selected, results.contains(selected) { return selected }
        return results.first
    }

    func title(_ slug: String) -> String {
        installed[slug]?.manifest.title ?? metadata[slug]?.title ?? slug.replacingOccurrences(of: "-", with: " ").capitalized
    }

    func source(_ slug: String) -> RaycastStoreSource? {
        if let reviewed = MacOSReviewedRaycastCommand.entry(forSlug: slug), runtimeConfiguration?.runHelperSHA256 != nil, installed[slug] == nil {
            return try? RaycastStoreSource(slug: slug, catalog: .init(revision: reviewed.revision, slugs: [slug]))
        }
        if installed[slug] == nil, runtimeConfiguration?.runHelperSHA256 != nil,
           let reviewed = MacOSReviewedStoreTool.productionSource(forSlug: slug) { return reviewed }
        return RaycastStorePresentationState.source(slug: slug, installed: installed[slug]?.source,
                                             detail: detailSource, catalog: index)
    }

    func revision(_ slug: String) -> String {
        source(slug)?.revision ?? ""
    }

    func showDetails(_ slug: String) {
        focusedPreferences = nil
        guard let pinned = source(slug) else { return }
        leaveUpdateList()
        selected = slug
        detailSource = pinned
        detailIcon = nil
        detail = slug
        model?.openPage(Self.detailID, origin: .search)
        Task { @MainActor in await self.refreshReadiness(slug) }
    }

    private func move(_ delta: Int) {
        guard detail == nil else { return }
        let results = results
        guard let current = selection(in: results), let offset = results.firstIndex(of: current) else { return }
        selected = results[NavigationBounds.move(offset, by: delta, count: results.count)]
    }

    private func closeDetail() {
        focusedPreferences = nil
        if let pinned = detailSource, pinned.revision != index?.revision { details.invalidate(pinned.slug) }
        detail = nil
        detailSource = nil
        detailIcon = nil
    }

    private func setQuery(_ value: String) {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized != query else { return }
        query = normalized
        selected = nil
        closeDetail()
    }

    private func setCategory(_ value: String) {
        category = value
        selected = nil
        closeDetail()
    }

    private func primaryAction(_ slug: String) -> LauncherAction? {
        return primaryAction(slug, among: installationActions(slug))
    }

    private func primaryAction(_ slug: String, among actions: [LauncherAction]) -> LauncherAction? {
        actions.first { $0.id.hasPrefix("store-run-") && $0.enabled } ?? actions.first { $0.id == "store-install" || $0.id == "store-settings" || $0.id == "store-reconcile" }
            ?? LauncherAction(id: "source", title: "在浏览器中打开", icon: "globe", enabled: sourceURL(slug) != nil) { self.openSource(slug) }
    }

    private func submit() {
        if let detail { _ = primaryAction(detail)?.invoke() }
        else if let selection { showDetails(selection) }
    }

    private func sourceURL(_ slug: String) -> URL? {
        guard let info = metadata[slug], let owner = info.owner ?? info.author,
              !owner.isEmpty, owner.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                (48...57).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
        return URL(string: "https://www.raycast.com")!.appendingPathComponent(owner).appendingPathComponent(slug)
    }

    private func openSource(_ slug: String) {
        if let url = sourceURL(slug) { NSWorkspace.shared.open(url) }
    }

    private func actions() -> [LauncherAction] {
        var actions: [LauncherAction] = []
        if let slug = detail ?? selection {
            if detail == nil {
                actions.append(.init(id: "details", title: "查看详情", icon: "sidebar.left", shortcut: .init(.return, modifiers: []),
                                     perform: { self.showDetails(slug) }))
            }
            var operations = installationActions(slug)
            if detail != nil, let primary = primaryAction(slug, among: operations), let index = operations.firstIndex(where: { $0.id == primary.id }) {
                var first = operations.remove(at: index)
                first.shortcut = .init(.return, modifiers: [])
                if first.id.hasPrefix("store-run-") { first.artwork = detailIcon }
                operations.insert(first, at: 0)
            }
            if detail == nil {
                let artwork = rowIcons.object(forKey: (revision(slug) + "/" + slug) as NSString)
                operations = ExtensionStoreMenu.directoryOperations(operations, installed: isInstalled(slug), artwork: artwork)
            }
            actions += operations
            actions += ExtensionStoreMenu.webActions(source: source(slug), storeURL: sourceURL(slug))
        }
        return actions
    }

    @Published fileprivate private(set) var updateMessage: String?
    fileprivate struct UpdateReview: Identifiable {
        let id: UUID
        let items: [RaycastPublicCatalog.UpdatePlan.Item]
        var message: String {
            let targets = items.map {
                let prefix = $0.replacing.pendingOperation ? "继续上次更新（本地） " : ""
                return prefix + "\($0.target.slug)  \($0.replacing.source.revision.prefix(10)) → \($0.target.revision.prefix(10))"
            }.joined(separator: "\n")
            return targets + "\n\n保留兼容的普通偏好和本地存储。已选文件、目录和应用在新版仍有相应权限时沿用，否则需重选。密码、工具与 AI 授权和默认关闭的命令需重新配置。各项独立更新，离开列表将停止后续更新。"
        }
    }

    @Published private var discoveredUpdates: RaycastPublicCatalog.UpdatePlan?
    private var discoveryID = UUID()
    private var listSession = UUID()
    @Published fileprivate private(set) var updating = false

    fileprivate func leaveUpdateList() {
        listSession = UUID()
        cancelUpdateCheck()
    }

    fileprivate func reviewUpdates(for slug: String? = nil) -> UpdateReview? {
        guard let plan = discoveredUpdates, canCheckUpdates else { return nil }
        if let slug {
            guard let receipt = installed[slug], let item = plan.one(receipt.id) else { return nil }
            return UpdateReview(id: discoveryID, items: [item])
        }
        return plan.all.isEmpty ? nil : UpdateReview(id: discoveryID, items: plan.all)
    }

    @MainActor fileprivate func confirmUpdates(_ review: UpdateReview) {
        guard review.id == discoveryID, canCheckUpdates, let backend else { return }
        // Inventory writes invalidate discovery. Only this confirmed snapshot survives them.
        let session = listSession
        let items = review.items
        cancelUpdateCheck()
        updating = true
        Task { @MainActor in
            defer { updating = false }
            var failures: [String] = []
            let result = await RaycastPublicCatalog.UpdatePlan.run(items, whileCurrent: {
                self.listSession == session && self.backend === backend
            }) { item in
                let slug = item.target.slug
                let expected = item.replacing
                if expected.pendingOperation {
                    guard let verified = try? await backend.pendingUpdateSource(replacing: expected),
                          verified == item.target else {
                        failures.append(slug)
                        return false
                    }
                }
                guard self.listSession == session, self.backend === backend, !Task.isCancelled,
                      self.inventoryStatus == nil, !self.configuring,
                      self.savingToolAuthorization == nil, self.savingAIRequestAuthorization == nil,
                      !self.presentation.needsReconciliation.contains(slug),
                      let current = self.installed[slug], current.id == expected.id,
                      current.generation == expected.generation, current.enabled == expected.enabled,
                      current.source == expected.source, current.pendingOperation == expected.pendingOperation,
                      current.pendingOperation || current.source != item.target,
                      await self.mutate(item.target, operation: .reviewedUpdate(expected)),
                      self.backend === backend, let updated = self.installed[slug], updated.id == expected.id,
                      updated.source == item.target, !updated.pendingOperation else {
                    failures.append(slug)
                    return false
                }
                return true
            }
            guard session == listSession, self.backend === backend else { return }
            let names = failures.isEmpty ? "" : "（" + failures.joined(separator: "、") + "）"
            updateMessage = "更新成功 \(result.succeeded) 个，失败 \(result.failed) 个\(names)，跳过 \(result.skipped) 个。"
        }
    }
    @Published fileprivate private(set) var updateCheck: Task<Void, Never>?

    fileprivate var canCheckUpdates: Bool {
        category == "__installed" && !updating && detail == nil && backendReady && inventoryStatus == nil && !configuring
            && pendingInstallations.isEmpty && updateCheck == nil
            && installed.keys.contains { $0 != MacOSReviewedDeveloperExamples.slug }
    }

    fileprivate func cancelUpdateCheck() {
        guard updateCheck != nil || updateMessage != nil || discoveredUpdates != nil else { return }
        updateCheck?.cancel()
        updateCheck = nil
        updateMessage = nil
        discoveryID = UUID()
        discoveredUpdates = nil
    }

    @MainActor fileprivate func checkUpdates() {
        guard canCheckUpdates, let backend else { return }
        cancelUpdateCheck()
        let receipts = installed.values.filter { $0.source.slug != MacOSReviewedDeveloperExamples.slug }
        // An inventory write cancels this task, even if a later write restores the same IDs.
        // Keep the discovery index separate from the directory and its installation pins.
        updateCheck = Task { @MainActor [weak self, catalog] in
            guard !Task.isCancelled else { return }
            do {
                let plan = try await catalog.updatePlan(for: receipts) {
                    try await backend.pendingUpdateSource(replacing: $0)
                }
                guard let self, !Task.isCancelled else { return }
                self.discoveredUpdates = plan
                let resumable = plan.all.filter { $0.replacing.pendingOperation }.count
                var messages = [String]()
                if plan.all.count > resumable { messages.append("\(plan.all.count - resumable) 个扩展有上游变化") }
                if resumable > 0 { messages.append("\(resumable) 个可继续上次更新") }
                if !plan.unchecked.isEmpty { messages.append("\(plan.unchecked.count) 个未能核实") }
                self.updateMessage = messages.isEmpty ? "未发现上游变化。" : messages.joined(separator: "，") + "。"
            } catch {
                guard !Task.isCancelled else { return }
                self?.updateMessage = "无法检查扩展更新，请稍后重试。"
            }
            self?.updateCheck = nil
        }
    }

    func refreshDirectory() {
        cancelUpdateCheck()
        listingCache.removeAllObjects()
        rowIcons.removeAllObjects()
        loadedDirectory = false
        details.clearFailures()
        refresh += 1
    }

    @MainActor func loadDirectory() async {
        guard !loadedDirectory else { return }
        status = nil
        do {
            let next = try await catalog.loadIndex()
            try Task.checkCancellation()
            if next.revision != index?.revision {
                details.reset(keeping: detailSource?.slug)
            }
            index = next
            loadedDirectory = true
        } catch {
            guard !Task.isCancelled else { return }
            status = index == nil ? "无法读取完整目录，请刷新重试。" : "刷新失败，正在显示上次完整目录。"
        }
    }

    func detailsFailed(_ slug: String) -> Bool {
        source(slug).map(details.failed) ?? false
    }

    @MainActor func loadDetails(_ slug: String, forOverview: Bool = false, retry: Bool = false) async {
        guard let pinned = source(slug) else { return }
        let changed = await details.load(pinned, retry: retry, isCurrent: {
            self.source(slug) == pinned && (!forOverview || self.detailSource == pinned)
        }, fetch: {
            try await self.catalog.loadDetails(slug: slug, revision: pinned.revision)
        })
        if changed { objectWillChange.send() }
    }

    func icon(_ name: String, slug: String, revision: String) async -> NSImage? {
        guard let data = try? await catalog.loadIcon(slug: slug, revision: revision, name: name),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) == "public.png" as CFString,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...2048).contains(width),
              let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...2048).contains(height),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 128
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: thumbnail, size: .zero)
    }
}

@MainActor
private struct ExtensionAIRequestSettings: View {
    @ObservedObject var configuration: AIConfiguration
    let installation: RaycastStoreInstallation
    let disabled: Bool
    let error: String?
    let select: (String, UUID?, String?) -> Void

    var body: some View {
        DisclosureGroup("扩展 AI 请求") {
            Text("为已审核的命令选择连接。默认关闭，每次发送仍需确认。停用或更新扩展后须重新授权。")
                .font(.caption).foregroundStyle(.secondary)
            let eligible = configuration.state.enabled ? configuration.state.connections.filter {
                AIReviewedExtensionRequest.isSelectable($0)
            } : []
            ForEach(installation.manifest.commands.filter { installation.reviewedAICommands.contains($0.id) }, id: \.id) { command in
                let grant = installation.aiRequestAuthorizations[command.id]
                let selected = grant?.connectionID
                Picker(command.title, selection: Binding(get: { selected }, set: {
                    if $0 != selected { select(command.id, $0, nil) }
                })) {
                    Text("不允许").tag(nil as UUID?)
                    if let selected, !eligible.contains(where: { $0.id == selected }) {
                        Text("当前连接不可用").tag(Optional(selected))
                    }
                    ForEach(eligible) { connection in
                        Text(connection.displayName + " · " + connection.destinationLabel).tag(Optional(connection.id))
                    }
                }.disabled(disabled)
                if let selected, eligible.contains(where: { $0.id == selected }) {
                    Picker("模型请求", selection: Binding(get: { grant?.modelSelector }, set: {
                        select(command.id, selected, $0)
                    })) {
                        Text("仅允许不指定模型的请求").tag(nil as String?)
                        ForEach(MacOSReviewedAIModels.selectors, id: \.self) { selector in
                            Text(selector.dropFirst("raycast-sdk:".count).replacingOccurrences(of: "_", with: " "))
                                .tag(Optional(selector))
                        }
                    }.disabled(disabled)
                }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

private struct InstalledExtensionSearchSettings: View {
    @ObservedObject var background: ExtensionBackgroundPreferences
    let refreshBinding: (String) -> Binding<Bool>?
    @ObservedObject var visibility: ExtensionSearchVisibility
    let model: Model
    let commands: [LauncherModule.Command]
    @State private var expanded = Set<String>()

    var body: some View {
        let ids = Set(commands.map { $0.declaration.id.rawValue })
        SettingsGroup {
            SettingsRow("在主搜索中显示", detail: visibility.showsExtensions
                ? "展开命令可单独设置。隐藏不影响快捷键和后台运行。" : "已在启动器设置中隐藏全部扩展命令。") {
                Toggle("显示此扩展的命令", isOn: Binding(
                    get: { ids.contains(where: visibility.isShown) },
                    set: { visibility.setShown($0, ids: ids) }
                )).labelsHidden().toggleStyle(SettingsSwitchStyle())
            }
        }
        ExtensionCommandPreferences(model: model, commands: commands) { command in
            let id = command.declaration.id.rawValue
            return CommandSettingsDisclosure(isExpanded: Binding(get: { expanded.contains(id) }, set: {
                if $0 { expanded.insert(id) } else { expanded.remove(id) }
            })) {
                AnyView(VStack {
                    SettingsRow("在主搜索中显示") {
                        Toggle("显示" + command.declaration.title, isOn: Binding(
                            get: { visibility.isShown(id) }, set: { visibility.setShown($0, ids: [id]) }
                        )).labelsHidden().toggleStyle(SettingsSwitchStyle())
                    }
                    if let binding = refreshBinding(id) {
                        SettingsRow("后台刷新", detail: "首次手动运行成功后自动开启。手动关闭后保持关闭。") {
                            Toggle("后台刷新", isOn: binding).labelsHidden().toggleStyle(SettingsSwitchStyle())
                        }
                    }
                })
            }
        }
    }
}

private struct InstalledExtensionSettings: View {
    @ObservedObject var store: ExtensionStoreController
    let model: Model
    let slug: String
    let commands: [LauncherModule.Command]

    let receipt: RaycastStoreInstallation

    private func refreshBinding(_ id: String) -> Binding<Bool>? {
        guard commands.contains(where: { $0.declaration.id.rawValue == id }),
              receipt.manifest.commands.contains(where: { $0.id == id && $0.supportsNoViewRefresh && receipt.allowsCommand($0) })
        else { return nil }
        return Binding(get: { store.background.enabled(id) }, set: { value in
            guard receipt.enabled, store.isCurrent(receipt), store.inventoryStatus == nil,
                  !store.pendingInstallations.contains(slug) else { return }
            store.background.setEnabled(value, for: id)
        })
    }

    private var commandRows: [LauncherModule.Command] {
        guard let receipt = store.installed[slug] else { return commands }
        let registered = Dictionary(uniqueKeysWithValues: commands.map { ($0.declaration.id.rawValue, $0) })
        return receipt.manifest.commands.compactMap { command -> LauncherModule.Command? in
            guard receipt.canOptIn(command) else { return registered[command.id] }
            var row = registered[command.id] ?? LauncherModule.Command(
                declaration: .init(id: .init(rawValue: command.id), title: command.title,
                                   detail: command.description ?? receipt.manifest.title, symbol: "puzzlepiece.extension",
                                   keywords: command.keywords, settingsPage: ExtensionStoreController.settingsID(receipt.id)))
            row.settingsEnabled = store.defaultOffBinding(receipt, command: command)
            return row
        }
    }

    var body: some View {
        SettingsPageSections {
            if let message = store.operationMessage(slug) { SettingsDescription(message) }
            let settingsCommands = commandRows
            if !settingsCommands.isEmpty {
                InstalledExtensionSearchSettings(background: store.background, refreshBinding: refreshBinding,
                                                 visibility: store.searchVisibility, model: model, commands: settingsCommands)
                    .disabled(store.installed[slug]?.enabled != true || store.pendingInstallations.contains(slug))
            }
            if let preferences = store.preferencesView(slug) { preferences }
            let samples = store.diagnostics(slug)
            if !samples.isEmpty {
                DisclosureGroup("本机运行诊断") {
                    ForEach(samples.indices, id: \.self) { index in
                        let sample = samples[index]
                        if let category = sample.exceptionCategory {
                            Text("异常类别：\(category.rawValue)")
                        } else if let bytes = sample.peakResidentBytes {
                            let peak = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
                            if let current = sample.residentBytes {
                                let resident = ByteCountFormatter.string(fromByteCount: Int64(current), countStyle: .memory)
                                Text("进程常驻内存 \(resident) · 峰值 \(peak)")
                            } else {
                                Text("进程峰值内存 \(peak)")
                            }
                        }
                    }
                }.font(.caption)
            }
            if let tools = store.toolAuthorizationView(slug) { tools }
            if let declarations = store.mcpDeclarationsView(slug) { declarations }
            if let requests = store.aiRequestAuthorizationView(slug, configuration: model.aiSettings) { requests }
        }
    }
}

private struct ExtensionStoreView: View {
    @ObservedObject var store: ExtensionStoreController
    var showsDetail = false
    @State private var confirmsSetup = false
    @State private var intent: ExtensionStoreController.InstallIntent?
    @State private var review: ExtensionStoreController.UpdateReview?

    var body: some View {
        Group {
            if showsDetail, let slug = store.detail { details(slug) }
            else { directory }
        }
        .task(id: store.refresh) { if !showsDetail { await store.restoreInstalled(); await store.loadDirectory() } }
        .onDisappear { if !showsDetail { store.leaveUpdateList() } }
        .alert(item: $review) { request in
            Alert(title: Text("确认更新 \(request.items.count) 个扩展？"), message: Text(request.message),
                  primaryButton: .default(Text("更新")) { store.confirmUpdates(request) },
                  secondaryButton: .cancel(Text("取消")))
        }
        .onReceive(store.enableForInstall) { request in
            guard showsDetail == (store.detail != nil), (store.detail ?? store.selection) == request.source.slug,
                  store.canConfigure else { return }
            if store.runtimePreference.shouldConnect {
                (NSApp.delegate as? Delegate)?.connectInstalledMacOSExtensions {
                    store.resumeInstall(request)
                }
            } else {
                intent = request
                confirmsSetup = true
            }
        }
        .extensionRuntimeSetupConfirmation(store: store, isPresented: $confirmsSetup, intent: intent)
    }

    @ViewBuilder private var runtimeSetup: some View {
        if !store.backendReady {
            if let error = store.configurationError {
                Text(error).font(.caption).foregroundStyle(.secondary)
            }
            if store.configuring {
                ProgressView().controlSize(.small)
            } else if store.canReplaceIncompatibleProfile {
                Button("恢复扩展…") { intent = nil; confirmsSetup = true }
            } else if !store.canConfigure {
                Text("此安装包仅提供目录浏览。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var directory: some View {
        let results = store.results
        let selection = store.selection(in: results)
        return SelectableResultList(selection: selection, query: store.query, firstResult: results.first,
                                    revealInitialSelection: true) {
            HStack {
                Text(store.categoryTitle)
                    .font(VisualStyle.sectionText).foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if store.category == "__installed" {
                    if store.updating {
                        ProgressView("正在更新…").controlSize(.small)
                    } else if store.updateCheck != nil {
                        Button("取消检查", action: store.cancelUpdateCheck).controlSize(.small)
                    } else {
                        if let all = store.reviewUpdates() {
                            Button("全部更新（\(all.items.count)）") { review = all }.controlSize(.small)
                        }
                        Button("检查扩展更新") { store.checkUpdates() }
                            .controlSize(.small).disabled(!store.canCheckUpdates)
                    }
                }
                Button("刷新目录", action: store.refreshDirectory).controlSize(.small).disabled(store.updating)
            }
            .padding(.horizontal, 9).padding(.top, 8).padding(.bottom, 7)
            if store.category == "__installed", let message = store.updateMessage {
                Text(message).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 9)
            }
            if let status = store.inventoryStatus {
                Text(status).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 9)
            }
            if let status = store.status {
                Text(status).font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 9).padding(.bottom, 7)
            }
            if results.isEmpty {
                Text(store.category == "__installed" ? "暂无匹配的已安装扩展" : (store.category == "all" && store.query.isEmpty ? "目录加载中或暂不可用" : "没有匹配的扩展")).foregroundStyle(.secondary).padding(9)
            }
            ForEach(results, id: \.self) { slug in
                HStack(spacing: 6) {
                    row(slug, selected: slug == selection)
                    if let item = store.reviewUpdates(for: slug) {
                        Button("更新") { review = item }.controlSize(.small)
                            .accessibilityLabel("更新 \(slug)")
                    }
                }
            }
        }
    }

    private func row(_ slug: String, selected: Bool) -> some View {
        let info = store.metadata[slug]
        return ResultListButton(id: slug, action: { store.showDetails(slug) }) {
            ResultListRow(selected: selected, height: 58) {
                ExtensionStoreIcon(store: store, slug: slug, name: info?.icon, revision: store.revision(slug))
            } content: {
                StoreDirectoryRow(store: store, slug: slug, title: store.title(slug), info: info,
                                  installed: store.isInstalled(slug), refresh: store.refresh)
            }
        }
        .task(id: store.revision(slug) + "/\(store.refresh)") { await store.loadDetails(slug) }
    }

    private func details(_ slug: String) -> some View {
        StoreProductOverview(store: store, slug: slug) {
            if store.canInstall(slug) { runtimeSetup }
        }.id(slug)

    }
}

private struct StoreDirectoryRow: View {
    let store: ExtensionStoreController
    let slug: String
    let title: String
    let info: RaycastPublicCatalog.Details?
    let installed: Bool
    let refresh: Int
    @State private var listing: RaycastPublicCatalog.Listing?

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(VisualStyle.rowText.weight(.medium))
                if let description = listing?.description ?? info?.description {
                    Text(description).font(VisualStyle.rowText).foregroundStyle(.secondary)
                }
            }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 10) {
                if installed { Image(systemName: "checkmark.circle").foregroundStyle(.mint).accessibilityLabel("已安装") }
                if listing?.tools?.isEmpty == false || store.hasTools(slug) { Image(systemName: "sparkles.rectangle.stack").help("提供 AI 工具") }
                if listing?.has_mcp == true { Image(systemName: "cpu").help("提供 MCP 服务") }
                if let count = listing?.download_count {
                    Label(count.formatted(.number.notation(.compactName)), systemImage: "arrow.down.circle")
                        .accessibilityLabel("安装次数 \(count)")
                }
                if let avatar = listing?.author.avatar {
                    StoreMedia(url: avatar, catalog: store.catalog, pixels: 40)
                        .frame(width: 17, height: 17).clipShape(Circle())
                }
            }.font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary).fixedSize()
        }
        .task(id: "\(info?.owner ?? info?.author ?? "")/\(refresh)") {
            guard let owner = info?.owner ?? info?.author else { return }
            let value = await store.listing(for: slug, owner: owner)
            if !Task.isCancelled { listing = value }
        }
    }
}

private struct ExtensionStoreIcon: View {
    let store: ExtensionStoreController
    let slug: String
    let name: String?
    let revision: String
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFit() }
            else {
                Image(systemName: "puzzlepiece.extension.fill")
                    .resizable().scaledToFit().padding(5)
                    .foregroundStyle(.secondary)
                    .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
        .task(id: revision + "/" + (name ?? "")) {
            image = nil
            guard let name else { return }
            let loaded = await store.icon(name, slug: slug, revision: revision)
            if !Task.isCancelled {
                image = loaded
                if let loaded { store.rowIcons.setObject(loaded, forKey: (revision + "/" + slug) as NSString) }
            }
        }
    }
}

/// Product information owns no command draft or executable metadata.
private struct StoreProductOverview<Setup: View>: View {
    @ObservedObject var store: ExtensionStoreController
    let slug: String
    @ViewBuilder let setup: () -> Setup
    @State private var listing: RaycastPublicCatalog.Listing?

    @State private var retryCount = 0
    @State private var retrying = false

    private var info: RaycastPublicCatalog.Details? { store.metadata[slug] }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    HStack(spacing: 24) {
                        Group {
                            if let icon = store.detailIcon {
                                Image(nsImage: icon).resizable().scaledToFit()
                            } else { Image(systemName: "puzzlepiece.extension").font(.largeTitle) }
                        }
                        .frame(width: 59, height: 59)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        VStack(alignment: .leading, spacing: 9) {
                            Text(store.title(slug)).font(.system(size: 25, weight: .bold))
                            HStack(spacing: 8) {
                                if let avatar = listing?.author.avatar {
                                    StoreMedia(url: avatar, catalog: store.catalog, pixels: 48)
                                        .frame(width: 18, height: 18).clipShape(Circle())
                                }
                                if let author = listing?.author.name ?? info?.author { Text(author) }
                                if let count = listing?.download_count {
                                    Label("\(count.formatted()) Installs", systemImage: "arrow.down.circle")
                                        .padding(.leading, 14)
                                }
                            }.font(.system(size: 14, weight: .medium))
                        }
                        Spacer(minLength: 4)
                        if let status = store.installationStatus(slug) {
                            let installed = store.isInstalled(slug)
                            Label(installed && status == "已安装并启用" ? "Installed" : status,
                                  systemImage: installed ? "checkmark.circle" : "info.circle")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(installed ? Color.mint : .secondary)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background((installed ? Color.mint : .secondary).opacity(0.1), in: Capsule())
                        }
                    }
                    if store.detailsFailed(slug) {
                        HStack {
                            Text("暂时无法加载扩展详情。").foregroundStyle(.secondary)
                            Button(retrying ? "正在重试…" : "重试") { retryCount += 1 }
                                .controlSize(.small).disabled(retrying)
                        }
                    }
                    if let media = listing?.metadata, !media.isEmpty {
                        let width = max(1, (geometry.size.width - 48 - 24) / 3)
                        ScrollView(.horizontal) {
                            LazyHStack(spacing: 12) {
                                ForEach(Array(media.prefix(24).enumerated()), id: \.offset) { _, url in
                                    StoreMedia(url: url, catalog: store.catalog, pixels: 768)
                                        .frame(width: width, height: width / 1.62)
                                        .clipShape(RoundedRectangle(cornerRadius: 12))
                                }
                            }
                        }.scrollIndicators(.hidden)
                    }
                    HStack(alignment: .top, spacing: 18) {
                        VStack(alignment: .leading, spacing: 8) {
                            sectionTitle("Description")
                            if let description = listing?.description ?? info?.description {
                                Text(description).textSelection(.enabled)
                            }
                        }.padding(.top, 12).frame(maxWidth: .infinity, alignment: .leading)
                        Divider()
                        VStack(alignment: .leading, spacing: 9) {
                            if let source = store.source(slug) {
                                sectionTitle("README")
                                Link(destination: StoreLinks(source: source, storeURL: nil).readme) {
                                    Label { Text("Open README") } icon: { Image(systemName: "arrow.up.right") }
                                        .labelStyle(StoreExternalLinkLabel())
                                }.foregroundStyle(.primary)
                            }
                            if let date = listing?.updated_at {
                                sectionTitle("Last update").padding(.top, 10)
                                Text(Date(timeIntervalSince1970: date).formatted(date: .long, time: .standard))
                            }
                        }.frame(width: max(120, (geometry.size.width - 48) * 0.31), alignment: .leading)
                    }.font(.system(size: 14, weight: .medium)).padding(.top, 12)
                    setup()
                }
                .padding(.horizontal, 24).padding(.top, 64).padding(.bottom, 56)
            }
        }
        .task(id: "\(store.revision(slug))/\(retryCount)") {
            let revision = store.revision(slug)
            listing = nil
            retrying = retryCount > 0
            await store.loadDetails(slug, forOverview: true, retry: retrying)
            guard !Task.isCancelled, store.detail == slug, store.revision(slug) == revision else { return }
            retrying = false
            guard let author = info?.owner ?? info?.author else { return }
            async let product = store.listing(for: slug, owner: author)
            if let name = info?.icon {
                let icon = await store.icon(name, slug: slug, revision: revision)
                guard !Task.isCancelled, store.detail == slug, store.revision(slug) == revision else { return }
                store.setDetailIcon(icon, slug: slug)
            }
            let loaded = await product
            guard !Task.isCancelled, store.detail == slug, store.revision(slug) == revision else { return }
            listing = loaded
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
    }
}

private struct StoreExternalLinkLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) { configuration.title; configuration.icon.foregroundStyle(.secondary) }
    }
}

private struct StoreMedia: View {
    private static let thumbnails: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    let url: URL
    let catalog: RaycastPublicCatalog
    let pixels: Int
    @State private var thumbnail: CGImage?

    var body: some View {
        ZStack {
            Rectangle().fill(.primary.opacity(0.09))
            if let thumbnail {
                Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
            } else { Image(systemName: "photo").foregroundStyle(.tertiary) }
        }.clipped().task(id: url) {
            let key = (url.absoluteString + "#thumbnail-\(pixels)") as NSString
            thumbnail = Self.thumbnails.object(forKey: key)
            guard thumbnail == nil else { return }
            guard let data = try? await catalog.listingImage(url),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: pixels
                  ] as CFDictionary), !Task.isCancelled else { return }
            Self.thumbnails.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
            thumbnail = image
        }
    }
}

extension View {
    func extensionRuntimeSetupConfirmation(store: ExtensionStoreController, isPresented: Binding<Bool>,
                                           intent: ExtensionStoreController.InstallIntent? = nil,
                                           importExamples: Bool = false) -> some View {
        let recovery = store.canReplaceIncompatibleProfile
        return alert(recovery ? "创建新的扩展空间？" : "启用扩展？", isPresented: isPresented) {
            Button("取消", role: .cancel) {}
            Button(recovery ? "创建" : (importExamples ? "启用并导入" : (intent == nil ? "启用" : "启用并继续安装"))) {
                guard recovery == store.canReplaceIncompatibleProfile else { return }
                (NSApp.delegate as? Delegate)?.connectInstalledMacOSExtensions(
                    createIfMissing: true, replaceIncompatibleProfile: recovery) {
                        if let intent { store.resumeInstall(intent) }
                        else if importExamples { Task { await store.importDeveloperExamples() } }
                    }
            }
        } message: {
            Text(recovery
                 ? "旧空间和数据会保留。新空间起初为空，需要重新安装扩展。"
                 : store.runtimePreference.paused
                    ? "将恢复已安装的第三方扩展、快捷键和后台任务，并沿用原有授权。"
                    : "第三方扩展会在这台 Mac 上运行代码。你可以在开发者设置中随时停用扩展。")
        }
    }
}

#if KEYLANE_LOCAL_STORE_TEST
struct PrebuiltTrial {
    let id = UUID()
    var name: String?
    var session: RaycastPrebuiltSession?
    var busy = false
    var active = false
    var status = ""
    var module: ModuleID { ModuleID(rawValue: "prebuilt:" + id.uuidString) }
    func commandID(_ name: String) -> String { module.rawValue + ":" + name }

    static func label(_ text: String) -> String {
        String(text.unicodeScalars.prefix(160).filter { !CharacterSet.controlCharacters.contains($0) })
    }
}

extension ExtensionStoreController {
    @MainActor func stopTrial() {
        trial.session?.revoke()
        trialTask?.cancel()
        trialTask = nil
        let previous = trial
        trial = PrebuiltTrial()
        guard previous.active, let model, let registry = model.launcherModules else { return }
        let ids = Set(previous.session?.commands.map { previous.commandID($0.name) } ?? [])
        model.forgetUninstalledCommands(ids)
        do { try registry.uninstall(previous.module) }
        catch {
            // Reentrant catalog updates reject mutation. The revoked ID is already unavailable.
            Task { @MainActor in try? registry.uninstall(previous.module) }
        }
    }

    @MainActor func prepareTrial(_ item: RaycastPrebuiltImport.Item) {
        guard trial.name == nil, developerMode, let backend, prebuiltInbox.packages.contains(item) else { return }
        let source = prebuiltInbox.inbox.appendingPathComponent(item.name, isDirectory: true)
        trial = PrebuiltTrial(name: item.name, busy: true, status: "正在检查可试用命令…")
        let id = trial.id
        trialTask = Task {
            defer { if trial.id == id { trial.busy = false } }
            do {
                let session = try await backend.preparePrebuilt(source)
                guard trial.id == id, self.backend === backend, developerMode else { session.revoke(); return }
                guard !session.commands.isEmpty else { session.revoke(); trial.status = "没有符合条件的命令。"; return }
                trial.session = session
                trial.status = "可试用的无界面命令（\(session.commands.count)）"
            } catch {
                if trial.id == id { trial.status = "检查失败或没有符合条件的无界面命令。" }
            }
        }
    }

    @MainActor func confirmTrial(_ id: UUID) {
        guard trial.id == id, developerMode, let backend, let registry = model?.launcherModules,
              let session = trial.session, !trial.active, !trial.busy else { return }
        trial.busy = true
        trial.status = "正在复核扩展内容…"
        trialTask = Task {
            defer { if trial.id == id { trial.busy = false } }
            do {
                try await Task.detached(priority: .userInitiated) { try session.checkCurrent() }.value
                guard trial.id == id, self.backend === backend, developerMode else { return }
                let current = { [weak self] in self?.trial.id == id && self?.developerMode == true }
                let commands = session.commands.map { command in
                    LauncherModule.Command(declaration: .init(id: .init(rawValue: trial.commandID(command.name)),
                        title: "本地试用 · " + PrebuiltTrial.label(command.title),
                        detail: (trial.name ?? "") + " · " + command.name, symbol: "shippingbox",
                        keywords: [command.name, command.title], destination: .action, settingsPage: ExtensionDeveloperModule.id),
                        available: current, execute: { [weak self] _ in
                            Task { @MainActor in self?.runTrial(id, command.name) }
                        })
                }
                try registry.install(LauncherModule(id: trial.module, origin: .installedExtension,
                    title: "本地试用 · " + (trial.name ?? ""), commands: commands,
                    registration: .init(isPresent: current, updates: Empty<Void, Never>().eraseToAnyPublisher())))
                trial.active = true
                trial.status = "已加入搜索（\(commands.count) 个命令）"
            } catch {
                guard trial.id == id else { return }
                session.revoke()
                trial.session = nil
                trial.status = "复核或注册失败，请取消后重新检查。"
            }
        }
    }

    @MainActor private func runTrial(_ id: UUID, _ name: String) {
        guard developerMode, trial.id == id, trial.active, !trial.busy, let backend,
              let session = trial.session, session.commands.contains(where: { $0.name == name }),
              model?.launcherModules?.isRegisteredCommandEnabled(.init(rawValue: trial.commandID(name))) == true else { return }
        trial.busy = true
        trialTask = Task {
            defer { if trial.id == id { trial.busy = false } }
            guard trial.id == id, !Task.isCancelled else { return }
            do {
                let message = try await backend.runPrebuilt(session, command: name)
                guard trial.id == id else { return }
                let feedback = message.map { "本地扩展消息 · " + PrebuiltTrial.label($0) } ?? "本地试用命令已完成。"
                (NSApp.delegate as? Delegate)?.showLauncherFeedback(feedback, style: .neutral)
            } catch {
                guard trial.id == id else { return }
                if session.isRevoked { stopTrial() }
                (NSApp.delegate as? Delegate)?.showLauncherFeedback("本地试用运行失败，请重新检查扩展。", style: .failure)
            }
        }
    }
}
#endif

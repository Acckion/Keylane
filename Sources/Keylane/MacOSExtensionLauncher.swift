import AppKit
import Combine
import KeylaneCore
import SwiftUI

@MainActor
func withMacOSExtensionPresentation(_ delegate: Delegate?, title: String = "扩展命令", execute: () async throws -> Void) async rethrows {
    let scope = delegate?.extensionNavigationScope()
    let display = delegate?.extensionDisplayPreferences()
    let desktop = delegate?.noViewDesktopScope(title: title)
    try await MacOSNoViewCapabilities.$allowsNavigation.withValue(scope) {
        try await MacOSNoViewCapabilities.$displayPreferences.withValue(display) {
            try await MacOSNoViewCapabilities.$desktop.withValue(desktop) { try await execute() }
        }
    }
}

@MainActor
enum MacOSExtensionInvocation {
    @TaskLocal static var input = MacOSReviewedCommandLifecycle.Input()

    static func run(_ backend: RaycastStoreInstallCoordinator, installation: RaycastStoreInstallation,
                    commandID: String, arguments: [String: String] = [:], input: MacOSReviewedCommandLifecycle.Input) async throws {
        for attempt in 0...12 {
            try Task.checkCancellation()
            do {
                try await backend.launch(installation, commandID: commandID, arguments: arguments, input: input)
                return
            } catch MacOSExtensionRunAdmission.Failure.busy where attempt < 12 {
                try await Task.sleep(for: .milliseconds(50))
            }
        }
    }
}

extension Delegate {
    @MainActor func connectInstalledMacOSExtensions(createIfMissing: Bool = false, replaceIncompatibleProfile: Bool = false,
        onReady: (@MainActor () -> Void)? = nil) {
        let store = model.extensionStore
        let defaults = UserDefaults.standard
        let preferenceKey = store.profilePreferenceKey
        let selector = defaults.string(forKey: preferenceKey)
        guard !store.configuring, !store.backendReady else { return }
        guard !replaceIncompatibleProfile || (createIfMissing && store.canReplaceIncompatibleProfile) else { return }
        let plan = store.runtimePreference.connection(confirmed: createIfMissing, replacing: replaceIncompatibleProfile)
        guard plan != .idle else { return }
        let creating = plan == .enroll
        if !creating { store.canReplaceIncompatibleProfile = false }
        store.configuring = true
        Task { @MainActor [weak self] in
            defer {
                store.configuring = false
                if store.backendReady { onReady?() }
            }
            guard let self else { return }
            do {
                let profileID: UUID
                switch plan {
                case .idle: return
                case .invalid: throw MacOSBuildProfile.Failure.identity
                case .reopen(let id): profileID = id
                case .enroll:
                    try MacOSBuildProfile.verifyRuntimeConfiguration(application: .main)
                    let approval = try MacOSBuildProfile.Approval(userConfirmed: createIfMissing)
                    let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                              appropriateFor: nil, create: true)
                    let profiles = support.appendingPathComponent("Keylane/ExtensionProfiles", isDirectory: true)
                    try FileManager.default.createDirectory(at: profiles, withIntermediateDirectories: true,
                                                            attributes: [.posixPermissions: 0o700])
                    let root = profiles.appendingPathComponent(approval.profileID.uuidString, isDirectory: true)
                    _ = try await MacOSBuildProfile.enroll(approval, root: root, application: .main)
                    profileID = approval.profileID
                }
                let runtimeID = store.runtimeID
                let backend = try await MacOSStoreBuildInstallationService.open(id: profileID, application: .main,
                    deliver: { [weak self, weak store] presentation in
                        guard let self, store?.runtimeID == runtimeID, store?.backendReady == true else {
                            if case .interactiveToast(_, _, _, _, let reply) = presentation { reply(0) }
                            return
                        }
                        self.presentMacOSExtensionEffect(presentation)
                    },
                    requiresRuntime: true)
                let installations = try await backend.installations()
                if creating {
                    if let selector {
                        let archiveKey = preferenceKey + ".previous"
                        var archived = defaults.stringArray(forKey: archiveKey) ?? []
                        if !archived.contains(selector) { archived.append(selector) }
                        defaults.set(archived, forKey: archiveKey)
                    }
                    defaults.set(profileID.uuidString, forKey: preferenceKey)
                }
                store.attach(backend)
                await store.restoreInstalled()
                for installation in installations {
                    await self.updateMacOSExtensionModule(installation, replacing: nil)
                }
            } catch MacOSBuildProfile.Failure.buildRecipeChanged,
                    RaycastStoreProtectedReceiptState.Failure.review(.migrationRequired),
                    RaycastStoreDiskRegistry.Failure.protectedStateRecovery(.migrationRequired) {
                store.canReplaceIncompatibleProfile = true
                store.configurationError = "旧版扩展无法安全迁移，已保留原有数据。"
            } catch let error where store.canReplaceMissingPreview(error, creating: creating) {
                store.canReplaceIncompatibleProfile = true
                store.configurationError = "旧版扩展缺少必要记录，已保留原有数据。"
            } catch RaycastStoreDiskRegistry.Failure.busy {
                store.configurationError = "另一实例正在使用此扩展配置。请退出另一实例后重试。"
            } catch {
                store.configurationError = "无法启动扩展。请确认已登录 macOS 并解锁钥匙串后重试。"
            }
        }
    }

    @MainActor func updateMacOSExtensionModule(_ installation: RaycastStoreInstallation?, replacing previousID: UUID?) async {
        let store = model.extensionStore
        if let previousID, previousID != installation?.id {
            store.discardMetadata(installationID: previousID)
            UserDefaults.standard.removeObject(forKey: "extensions.confirmations." + previousID.uuidString)
        }
        guard let backend = store.backend, let registry = model.launcherModules else { return }
        do {
            if let previousID, previousID != installation?.id {
                if store.launcherModules[previousID]?.installed == true {
                    try registry.uninstall(.init(rawValue: "store:" + previousID.uuidString))
                }
                store.launcherModules.removeValue(forKey: previousID)
            }
            guard let installation, store.launcherModules[installation.id]?.generation != installation.generation else { return }
            store.discardMetadata(installationID: installation.id)
            let adapter = InstalledMacOSExtension(installation: installation, backend: backend, delegate: self)
            let module = await adapter.module()
            guard let module, store.backend === backend, store.isCurrent(installation) else { return }
            try registry.install(module)
            store.launcherModules[installation.id] = (installation.generation, true)
        } catch {
            showLauncherFeedback("无法更新启动器中的扩展命令。", style: .failure)
        }
    }

    @MainActor func openMacOSExtensionLink(_ link: MacOSReviewedCommandLifecycle.Link) {
        guard let installation = model.extensionStore.activeInstallation(commandID: link.commandID),
              let command = installation.manifest.commands.first(where: { $0.id == link.commandID }),
              model.launcherModules?.isRegisteredCommandEnabled(.init(rawValue: link.commandID)) == true else {
            showLauncherFeedback("未找到可用的扩展命令。", style: .failure)
            return
        }
        let alert = NSAlert()
        alert.messageText = "运行扩展命令？"
        alert.informativeText = installation.manifest.title + " · " + command.title
        alert.addButton(withTitle: "运行")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        dispatchMacOSExtension(installationID: installation.id.uuidString, generation: installation.generation,
                              target: link.commandID, input: link.input, arguments: link.arguments)
    }

    @MainActor private func dispatchMacOSExtension(installationID: String, generation: UInt64, target: String,
                                                 input: MacOSReviewedCommandLifecycle.Input, arguments: [String: String],
                                                 source: String? = nil, sourceInstallationID: String? = nil) {
        guard let installation = model.extensionStore.activeInstallation(commandID: target, id: installationID, generation: generation),
              let entry = installation.manifest.commands.first(where: { $0.id == target }),
              model.launcherModules?.isRegisteredCommandEnabled(.init(rawValue: target)) == true,
              input.type != .background || entry.mode != .view else { return }
        let ordered: [String]
        if let review = installation.argumentEntry(target) {
            guard let values = review.orderedArguments(arguments) else { return }
            ordered = values
        } else {
            guard arguments.isEmpty else { return }
            ordered = []
        }
        // Keep the originating page intact when the target or its arguments are rejected.
        if let source, model.pageID.rawValue == "extension-view:" + (sourceInstallationID ?? installationID) + ":" + source {
            model.pageID = .root
        }
        MacOSExtensionInvocation.$input.withValue(input) {
            model.runCommand(.init(rawValue: target), origin: .menu, arguments: ordered)
        }
    }

    @MainActor private func openMacOSExtensionFeedbackSettings(_ link: MacOSNoViewCapabilities.FeedbackSettingsLink) {
        guard let backend = model.extensionStore.backend else { return }
        Task { @MainActor [weak self] in
            guard await backend.isFeedbackSettingsCurrent(link), let self,
                  self.window?.isVisible == true, self.model.extensionStore.backend === backend,
                  self.model.extensionStore.activeInstallation(commandID: link.commandID, id: link.installationID.uuidString,
                                                               generation: link.generation) != nil,
                  self.model.launcherModules?.isRegisteredCommandEnabled(.init(rawValue: link.commandID)) == true else { return }
            self.model.extensionStore.showPreferences(installationID: link.installationID.uuidString,
                                                       generation: link.generation, commandID: link.commandID, model: self.model)
        }
    }

    @MainActor private func extensionToast(_ toast: RaycastStoreToastState.Presentation) -> (String, ToastStyle) {
        let style: ToastStyle
        switch toast.style {
        case .success: style = .success
        case .failure: style = .failure
        case .animated: style = .neutral
        }
        return ([toast.title, toast.message ?? ""].filter { !$0.isEmpty }.joined(separator: " · "), style)
    }

    @MainActor private func showExtensionCelebration() {
        guard let view = window?.contentView, window?.isVisible == true,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            showLauncherFeedback("🎉", style: .success)
            return
        }
        view.wantsLayer = true
        let rain = CAEmitterLayer()
        rain.frame = view.bounds
        rain.masksToBounds = true
        rain.emitterShape = .line
        rain.emitterSize = CGSize(width: view.bounds.width, height: 1)
        rain.emitterPosition = CGPoint(x: view.bounds.midX, y: view.bounds.maxY)
        rain.emitterCells = [NSColor.systemYellow, .systemPink, .systemBlue, .systemGreen].map { color in
            let cell = CAEmitterCell()
            let image = NSImage(size: NSSize(width: 7, height: 11), flipped: false) { rect in
                color.setFill()
                rect.fill()
                return true
            }
            cell.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            cell.birthRate = 45
            cell.lifetime = 2
            cell.emissionLongitude = -.pi / 2
            cell.emissionRange = .pi / 3
            cell.velocity = 220
            cell.yAcceleration = -300
            cell.spinRange = 8
            return cell
        }
        view.layer?.addSublayer(rain)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            rain.birthRate = 0
            try? await Task.sleep(for: .seconds(2))
            rain.removeFromSuperlayer()
        }
    }

    @MainActor private func presentMacOSExtensionEffect(_ presentation: MacOSNoViewCapabilities.Presentation) {
        switch presentation {
        case .celebrate:
            showExtensionCelebration()
        case .playAsset(let data):
            NSSound(data: data)?.play()
        case .toast(let toast) where toast.isHUD, .liveToast(_, .some(let toast), _) where toast.isHUD:
            showDesktopHUD(toast.title, style: .success)
        case .toast(let toast):
            let (message, style) = extensionToast(toast)
            showLauncherFeedback(message, style: style)
        case .interactiveToast(let owner, let toast, let primary, let secondary, let reply):
            guard let window, window.isVisible else { reply(0); return }
            let (message, style) = extensionToast(toast)
            let runtimeID = model.extensionStore.runtimeID
            model.footerFeedback.showInteractive(message, style: style, in: window, owner: owner,
                                                 primary: primary, secondary: secondary) { [weak self, weak window] choice in
                guard let self, let window, self.window === window, window.isVisible,
                      self.model.extensionStore.runtimeID == runtimeID, self.model.extensionStore.backendReady else {
                    reply(0)
                    return
                }
                reply(choice)
            }
        case .liveToast(let owner, let toast, let starts):
            if let toast {
                guard let window, window.isVisible,
                      starts || model.footerFeedback.extensionOwner == owner else { return }
                let (message, style) = extensionToast(toast)
                model.footerFeedback.show(message, style: style, in: window, extensionOwner: owner)
            } else {
                model.footerFeedback.endExtensionFeedback(owner, keepFinal: false)
            }
        case .finishLiveToast(let owner, let keepFinal, let settings):
            if keepFinal, let settings, let window, window.isVisible {
                model.footerFeedback.offerExtensionFailureAction(owner, in: window, message: "骰子范围无效", title: "打开命令设置") { [weak self] in
                    self?.openMacOSExtensionFeedbackSettings(settings)
                }
            }
            model.footerFeedback.endExtensionFeedback(owner, keepFinal: keepFinal)
        case .closeWindow(let clearSearch, let behavior):
            guard MacOSNoViewCapabilities.navigationCommitted else { return }
            hideLauncher(suspendReturn: behavior == .suspended)
            if behavior == .immediate || (behavior == .default && clearSearch) {
                model.pageID = .root
            }
            if clearSearch {
                if model.pageID == .root {
                    clearExtensionSearch(forceScrollToTop: true)
                } else {
                    // Suspended commands retain their own query, independently of root search.
                    NotificationCenter.default.post(name: .launcherClearSavedSearch, object: nil)
                }
            }
        case .clearSearch(let forceScroll):
            guard MacOSNoViewCapabilities.navigationCommitted else { return }
            clearExtensionSearch(forceScrollToTop: forceScroll)
        case .popToRoot(let clear):
            guard MacOSNoViewCapabilities.navigationCommitted else { return }
            model.pageID = .root
            if clear { clearExtensionSearch(forceScrollToTop: true) }
        case .diagnostics(let installationID, let generation, let samples):
            model.extensionStore.recordDiagnostics(installationID: installationID, generation: generation, samples: samples)
        case .openPreferences(let installationID, let generation, let commandID):
            guard MacOSNoViewCapabilities.navigationCommitted else { return }
            model.extensionStore.showPreferences(installationID: installationID, generation: generation, commandID: commandID, model: model)
        case .commandMetadata(let installationID, let generation, let commandID, let metadata):
            model.extensionStore.recordMetadata(installationID: installationID, generation: generation, commandID: commandID, metadata: metadata)
        case .launchCommand(let installationID, let generation, let source, let launch):
            // Capture both generations before deferring out of the source lease lock.
            guard let target = model.extensionStore.launchTarget(launch, source: source),
                  let destination = model.extensionStore.activeInstallation(commandID: target) else { return }
            Task { @MainActor [weak self] in
                guard let self,
                      self.model.extensionStore.activeInstallation(commandID: source, id: installationID, generation: generation) != nil,
                      self.model.extensionStore.launchTarget(launch, source: source) == target else { return }
                self.dispatchMacOSExtension(installationID: destination.id.uuidString, generation: destination.generation,
                                            target: target, input: launch.input, arguments: launch.arguments ?? [:],
                                            source: source, sourceInstallationID: installationID)
            }
        case .desktop: break
        case .copy(let text):
            if !ExtensionClipboardContent(text: text).write(to: .general) {
                showLauncherFeedback("无法复制到剪贴板。", style: .failure)
            }
        }
    }
}

@MainActor private final class InstalledMacOSExtension {
    let installation: RaycastStoreInstallation
    let backend: RaycastStoreInstallCoordinator
    weak var delegate: Delegate?
    private var running: Task<Void, Never>?
    private var queued: (String, [String: String], MacOSReviewedCommandLifecycle.Input)?
    private var runningBackgroundCommand: String?
    private let background: ExtensionBackgroundPreferences
    private var schedules: [String: ExtensionRefreshSchedule] = [:]
    private var refreshTimers: [String: Task<Void, Never>] = [:]
    private var refreshObservers: Set<AnyCancellable> = []
    private var sleeping = false
    private var stopped = false

    init(installation: RaycastStoreInstallation, backend: RaycastStoreInstallCoordinator, delegate: Delegate) {
        self.installation = installation
        self.backend = backend
        self.delegate = delegate
        background = delegate.model.extensionStore.background
    }

    private func inlineFields(_ review: MacOSReviewedRaycastCommand.Entry,
                              manifest: [RaycastExtensionManifest.Field]) -> [InlineArgument] {
        review.argumentNames.enumerated().map { index, name in
            let field = manifest.first { $0.name == name }
            let label = field?.placeholder ?? (index == 0 ? review.argumentLabel : nil) ?? name
            let choices = index == 0 ? review.argumentChoices.map { InlineArgument.Choice($0.title, $0.value) } : []
            return InlineArgument(label, required: index < review.argumentCount.lowerBound,
                                  choices: choices, secure: field?.type == "password")
        }
    }

    func module() async -> LauncherModule? {
        guard let model = delegate?.model else { return nil }
        let settingsID = ExtensionStoreController.settingsID(installation.id)
        let developerExample = installation.source == MacOSReviewedDeveloperExamples.source
        let store = model.extensionStore
        let available = { [weak store] in !developerExample || store?.developerMode == true }
        var commands: [LauncherModule.Command] = []
        var pages: [LauncherPage] = []
        var menus: [MacOSExtensionMenuBarCommand] = []
        for command in installation.manifest.commands where installation.allowsCommand(command) {
            guard let readiness = try? await backend.launchReadiness(installationID: installation.id, commandID: command.id),
                  readiness == .ready || readiness == .preferencesRequired else { continue }
            let subtitle: () -> String? = { [weak delegate] in
                delegate?.model.extensionStore.metadataSubtitle(command.id, installation: self.installation)
            }
            if command.mode == .menuBar, let delegate {
                let menu = MacOSExtensionMenuBarCommand(installation: installation, command: command, backend: backend, delegate: delegate)
                menus.append(menu)
                commands.append(.init(declaration: .init(id: .init(rawValue: command.id), title: command.title,
                    detail: installation.manifest.title, symbol: "menubar.rectangle", keywords: command.keywords, settingsPage: settingsID),
                    metadataSubtitle: subtitle, execute: { _ in menu.activate(input: MacOSExtensionInvocation.input) }))
                continue
            }
            if command.mode == .view {
                guard let delegate else { continue }
                let view = MacOSLauncherExtensionPage(installation: installation, command: command, backend: backend, delegate: delegate,
                    makeAIRequest: { [weak delegate, installation] broker in
                        guard let model = delegate?.model else { return nil }
                        return model.extensionStore.makeAIRequest(installation: installation, command: command,
                            configuration: model.aiSettings, runtime: model.aiRuntime, broker: broker)
                    })
                pages.append(view.page)
                let reviewed = installation.argumentEntry(command.id)
                let names = reviewed?.argumentNames ?? []
                let acceptsFallback = !developerExample && reviewed?.promptsForLocalText != true
                commands.append(.init(declaration: .init(id: .init(rawValue: command.id), title: command.title,
                    detail: command.description ?? installation.manifest.title, symbol: "puzzlepiece.extension",
                    keywords: command.keywords, settingsPage: settingsID), metadataSubtitle: subtitle, available: available,
                    acceptsFallbackQuery: acceptsFallback, fallbackExecute: !acceptsFallback ? nil : { query in
                        let input = MacOSReviewedCommandLifecycle.Input(fallbackText: query)
                        guard input.valid else { return false }
                        MacOSExtensionInvocation.$input.withValue(input) { view.open(origin: .search) }
                        return true
                    }, execute: { origin in view.open(origin: origin) },
                    arguments: reviewed.flatMap { review in
                        guard !names.isEmpty else { return nil }
                        return .init(count: review.argumentCount, inlineFields: self.inlineFields(review, manifest: command.arguments), execute: { origin, values in
                            guard let arguments = review.namedArguments(values) else { return }
                            view.open(origin: origin, arguments: arguments)
                        })
                    }))
                continue
            }
            guard command.mode == .noView else { continue }
            let reviewed = installation.argumentEntry(command.id)
            let inputs = reviewed?.argumentNames ?? []
            let allowsFallbackInput = !developerExample && reviewed?.promptsForLocalText != true && inputs.count <= 1 && reviewed?.argumentChoices.isEmpty != false
            commands.append(.init(declaration: .init(id: .init(rawValue: command.id), title: command.title,
                detail: command.description ?? installation.manifest.title, symbol: "puzzlepiece.extension",
                keywords: command.keywords, settingsPage: settingsID), metadataSubtitle: subtitle,
                settingsEnabled: installation.canOptIn(command) ? model.extensionStore.defaultOffBinding(installation, command: command) : nil,
                available: available, acceptsFallbackQuery: allowsFallbackInput && !command.disabledByDefault,
                fallbackExecute: !allowsFallbackInput || command.disabledByDefault ? nil : { query in
                    let input = MacOSReviewedCommandLifecycle.Input(fallbackText: query)
                    guard input.valid, inputs.isEmpty || query.utf8.count <= 256 else { return false }
                    self.run(command.id, arguments: inputs.first.map { [$0: query] } ?? [:], input: input)
                    return true
                }, execute: { _ in self.run(command.id) },
                arguments: reviewed.flatMap { review in
                    guard !inputs.isEmpty else { return nil }
                    return .init(count: review.argumentCount, inlineFields: self.inlineFields(review, manifest: command.arguments), execute: { _, values in
                        guard let arguments = review.namedArguments(values) else { return }
                        self.run(command.id, arguments: arguments)
                    })
                }))
        }
        let visibility = store.searchVisibility
        for index in commands.indices {
            let id = commands[index].declaration.id.rawValue
            commands[index].visibleInSearch = { visibility.publishes(id) }
        }
        let ids = Set(commands.map { $0.declaration.id.rawValue })
        let visibilityUpdates = visibility.changes.filter { affected in
            affected.map { !ids.isDisjoint(with: $0) } ?? true
        }.map { _ in () }.eraseToAnyPublisher()
        let settings = model.extensionStore.settingsPage(for: installation, commands: commands, model: model)
        return LauncherModule(id: .init(rawValue: "store:" + installation.id.uuidString),
            origin: .installedExtension, title: installation.manifest.title, commands: commands, pages: pages, settings: [settings],
            services: commands.isEmpty ? [] : [.init(start: { self.startRefresh(); menus.forEach { $0.restore() } },
                             stop: { self.stopRefresh(); menus.forEach { $0.stop() } })],
            searchUpdates: delegate.map { delegate in
                let id = installation.id
                let metadata = delegate.model.extensionStore.metadataUpdates.filter { $0 == id }.map { _ in () }.eraseToAnyPublisher()
                return developerExample ? [visibilityUpdates, metadata, store.$developerMode.dropFirst().map { _ in () }.eraseToAnyPublisher()] : [visibilityUpdates, metadata]
            } ?? [],
            registration: .init(isPresent: { [weak store] in store?.backend === self.backend },
                                updates: store.runtimeChanges.eraseToAnyPublisher(),
                                isEnabled: { self.installation.enabled }, generation: { self.installation.generation }))
    }

    private var periodicCommands: [RaycastExtensionManifest.Command] {
        installation.manifest.commands.filter { $0.supportsNoViewRefresh }
    }

    private func startRefresh() {
        stopped = false
        let ids = Set(periodicCommands.map(\.id))
        guard !ids.isEmpty else { return }
        background.changes.filter { ids.contains($0) }.sink { [weak self] _ in
            self?.reconcileRefresh()
        }.store(in: &refreshObservers)
        let notifications = NSWorkspace.shared.notificationCenter
        notifications.publisher(for: NSWorkspace.willSleepNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.queued = nil
                self.sleeping = true
                self.reconcileRefresh()
            }.store(in: &refreshObservers)
        notifications.publisher(for: NSWorkspace.didWakeNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.sleeping = false
                self.reconcileRefresh()
            }.store(in: &refreshObservers)
        delegate?.model.launcherModules?.availabilityChanges.sink { [weak self] _ in
            self?.reconcileRefresh()
        }.store(in: &refreshObservers)
        reconcileRefresh()
    }

    private func stopRefresh() {
        stopped = true
        refreshObservers.removeAll()
        reconcileRefresh()
        queued = nil
        running?.cancel()
    }

    private func reconcileRefresh() {
        if let pending = queued,
           delegate?.model.launcherModules?.isRegisteredCommandEnabled(.init(rawValue: pending.0)) != true {
            queued = nil
        }
        if let command = runningBackgroundCommand,
           stopped || sleeping || !background.enabled(command) || delegate?.model.launcherModules?.isRegisteredCommandEnabled(.init(rawValue: command)) != true {
            running?.cancel()
        }
        let enabled = stopped || sleeping ? [] : periodicCommands.filter {
            background.enabled($0.id) &&
                delegate?.model.launcherModules?.isRegisteredCommandEnabled(.init(rawValue: $0.id)) == true
        }
        let wanted = Set(enabled.map(\.id))
        for id in Array(refreshTimers.keys) where !wanted.contains(id) { refreshTimers.removeValue(forKey: id)?.cancel() }
        for command in enabled where refreshTimers[command.id] == nil {
            let id = command.id
            if schedules[id] == nil {
                schedules[id] = .init(kind: .noView, commandID: id, intervalSeconds: command.backgroundIntervalSeconds)
            }
            guard schedules[id] != nil else { continue }
            refreshTimers[id] = Task { @MainActor [weak self] in
                while !Task.isCancelled, let delay = self?.schedules[id]?.delaySeconds {
                    do { try await Task.sleep(for: .seconds(delay), tolerance: .seconds(10)) }
                    catch { return }
                    guard let self, !Task.isCancelled, self.background.enabled(id),
                          self.delegate?.model.launcherModules?.isRegisteredCommandEnabled(.init(rawValue: id)) == true else { return }
                    guard self.running == nil else { continue }
                    self.run(id, input: .init(type: .background))
                    await self.running?.value
                }
            }
        }
    }

    private func run(_ commandID: String, arguments: [String: String] = [:],
                     input requested: MacOSReviewedCommandLifecycle.Input? = nil) {
        let input = requested ?? MacOSExtensionInvocation.input
        guard !stopped else { return }
        guard running == nil else {
            switch ExtensionRefreshSchedule.busyAction(input: input, polling: runningBackgroundCommand != nil,
                                                       queued: queued != nil) {
            case .preempt:
                queued = (commandID, arguments, input)
                running?.cancel()
            case .enqueue: queued = (commandID, arguments, input)
            case .ignore: break
            }
            return
        }
        runningBackgroundCommand = input.type == .background ? commandID : nil
        running = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.running = nil
                self.runningBackgroundCommand = nil
                if let queued = self.queued {
                    self.queued = nil
                    if !self.stopped, !self.sleeping,
                       self.delegate?.model.launcherModules?.isRegisteredCommandEnabled(.init(rawValue: queued.0)) == true {
                        self.run(queued.0, arguments: queued.1, input: queued.2)
                    }
                }
            }
            // A module can stop after this task is queued but before its first turn.
            guard !Task.isCancelled, !self.stopped else { return }
            do {
                try await withMacOSExtensionPresentation(self.delegate, title: self.installation.manifest.title + " · " + (self.installation.manifest.commands.first(where: { $0.id == commandID })?.title ?? commandID)) {
                    try await MacOSExtensionInvocation.run(self.backend, installation: self.installation, commandID: commandID, arguments: arguments, input: input)
                }
                guard !Task.isCancelled, !self.stopped else { return }
                self.schedules[commandID]?.record(success: true)
                if input.type == .userInitiated, !input.forwarded, self.periodicCommands.contains(where: { $0.id == commandID }) {
                    self.background.userRunSucceeded(commandID)
                }
                if input.type == .userInitiated, MacOSReviewedRaycastCommand.entry(forCommandID: commandID) == nil {
                    self.delegate?.showLauncherFeedback("扩展命令已完成。", style: .success)
                }
            }
            catch is CancellationError {}
            catch {
                guard !Task.isCancelled, !self.stopped else { return }
                if input.type == .background { self.schedules[commandID]?.record(success: false) }
                if input.type == .userInitiated { self.delegate?.showLauncherFeedback("扩展命令未能完成。", style: .failure) }
            }
        }
    }
}

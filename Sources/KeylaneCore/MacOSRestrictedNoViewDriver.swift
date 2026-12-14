import KeylaneBootstrapWire
import Foundation
import os

/// A fresh signed helper per invocation. Construction requires a trusted
/// verifier from the native host composition, never a path from the command.
package struct MacOSRestrictedNoViewDriver: MacOSExtensionNoViewDriver {
    package enum Failure: Error { case invalidArtifact, rejected }

    // A menu kept open for interaction owns a single helper, just like a view.
    // Keep an absolute lifetime even when the user continues clicking.
    static func viewSessionTimeout(_ launch: StoreGuestLaunchContext) -> Duration {
        launch.mode == .menuBar && !launch.isLocalTrialCommand ? .seconds(12) : .seconds(180)
    }

    private let runtime: URL
    private let hostVersion: String
    private let expectedDigest: String
    private let signingRequirement: String
    private let deliver: MacOSNoViewCapabilities.Presenter?
    private let ownership: MacOSStoreOwnership?
    private let storage: MacOSReviewedRaycastStorage?
    // Only a trusted host may supply a single-name grant for this specific run.
    typealias LocalApproval = @Sendable (StoreGuestRunTicket) -> MacOSReviewedLocalName?
    typealias UnixApproval = @Sendable (StoreGuestRunTicket) -> MacOSReviewedUnixHTTP?
    private let unixApproval: UnixApproval
    private let localApproval: LocalApproval
    private let network: MacOSReviewedHTTP?

    /// The composition root supplies the digest from the verified app profile
    /// and a signing requirement scoped to this helper's publisher and role.
    init(application: Bundle, expectedDigest: String, signingRequirement: String, ownership: MacOSStoreOwnership? = nil,
         deliver: MacOSNoViewCapabilities.Presenter? = nil, storage: MacOSReviewedRaycastStorage? = nil,
         network: MacOSReviewedHTTP? = nil, localApproval: @escaping LocalApproval = { _ in nil },
         unixApproval: @escaping UnixApproval = { _ in nil }) {
        runtime = application.bundleURL.resolvingSymlinksInPath()
            .appendingPathComponent("Contents/Helpers/KeylaneExtensionRun.app")
        let version = application.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        hostVersion = version.flatMap { $0.isEmpty || $0.utf8.count > 64 ? nil : $0 } ?? "0.0.0"
        self.expectedDigest = expectedDigest
        self.signingRequirement = signingRequirement
        self.ownership = ownership
        self.deliver = deliver
        self.storage = storage
        self.network = network
        self.unixApproval = unixApproval
        self.localApproval = localApproval
    }

    func verifiedHelper() throws -> URL {
        let helper = runtime.appendingPathComponent("Contents/MacOS/keylane-extension-run")
        guard helper.standardizedFileURL == helper.resolvingSymlinksInPath() else { throw Failure.rejected }
        try MacOSBuildProfile.check(runtime, requirement: signingRequirement,
                                   entitlements: ["com.apple.security.app-sandbox": true])
        let values = try helper.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0, size <= 16 * 1024 * 1024,
              MacOSExtensionBuild.hash(try Data(contentsOf: helper)) == expectedDigest else { throw Failure.rejected }
        return helper
    }

    // Only the catalogue can be requested during the first render. Other
    // desktop reads still need a current interaction and their own grants.
    static func allowsInitialCatalogue(_ launch: StoreGuestLaunchContext,
                                       query: MacOSReviewedDesktopAction.Query, url: String?) -> Bool {
        #if KEYLANE_LOCAL_STORE_TEST
        return launch.isLocalTrialCommand && launch.mode == .view && launch.invocation.type == .userInitiated
            && !launch.invocation.forwarded && query == .applications && url == nil
        #else
        return false
        #endif
    }

    func canDeliver(capabilities: Set<String>) -> Bool {
        deliver != nil || capabilities.isDisjoint(with: MacOSNoViewCapabilities.navigation.union(MacOSNoViewCapabilities.lifecycle).union([MacOSNoViewCapabilities.toast, MacOSNoViewCapabilities.liveToast, MacOSNoViewCapabilities.clipboard, MacOSNoViewCapabilities.openPreferences]))
    }

    // Called only after this same ticket is consumed and the helper verified.
    // Mere presence of a manifest field cannot supply this capability.
    static func viewTimerTicket(_ ticket: StoreGuestRunTicket) -> StoreGuestRunTicket? {
        guard ticket.launchContext.mode == .view, ticket.allowsEffect(MacOSNoViewCapabilities.timers) else { return nil }
        return ticket
    }

    enum ToolPhase: String, Encodable { case confirmation, approvedExecution }

    /// Pure-JS Tool transport. The caller resolves an entry from trusted admission.
    package func runTool(bytes: Data, entry: MacOSReviewedExtensionAITools.Entry,
                         arguments: [String: AIToolValue], didStart: (@Sendable (Int32) -> Void)? = nil) async throws -> String {
        try await runToolPhase(bytes: bytes, entry: entry, arguments: arguments, phase: nil, didStart: didStart)
    }

    func runToolPhase(bytes: Data, entry: MacOSReviewedExtensionAITools.Entry,
                      arguments: [String: AIToolValue], phase: ToolPhase?,
                      didStart: (@Sendable (Int32) -> Void)? = nil) async throws -> String {
        struct Request: Encodable {
            let source: String
            let input: [String: AIToolValue]
            let phase: ToolPhase?
        }
        struct Reply: Decodable { let text: String }
        guard (1...256 * 1024).contains(bytes.count), MacOSExtensionBuild.hash(bytes) == entry.artifactDigest,
              let source = String(data: bytes, encoding: .utf8) else { throw Failure.invalidArtifact }
        let request = try JSONEncoder().encode(Request(source: source, input: arguments, phase: phase))
        guard request.count <= 384 * 1024 else { throw Failure.rejected }
        let process = MacOSOwnedHelperProcess()
        let reply: Data = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result {
                        let helper = try verifiedHelper()
                        return try process.run(helper: helper, input: request, timeout: .seconds(5), outputLimit: 64 * 1024,
                                               ownership: ownership?.descriptor, arguments: ["--reviewed-ai-tool"], didStart: didStart)
                    })
                }
            }
        } onCancel: { process.cancel() }
        try Task.checkCancellation()
        let result = try JSONDecoder().decode(Reply.self, from: reply)
        guard result.text.utf8.count <= 8192 else { throw Failure.rejected }
        return result.text
    }

    package func runView(bytes: Data, ticket: StoreGuestRunTicket,
                         presentation: MacOSReviewedViewSession.Presentation) async throws {
        guard !(ticket.launchContext.mode == .menuBar && ticket.capabilities.contains(MacOSNoViewCapabilities.timers)),
              MacOSReviewedViewSession.canRun(ticket.capabilities), canDeliver(capabilities: ticket.capabilities),
              !bytes.isEmpty, bytes.count <= 4 * 1024 * 1024,
              MacOSExtensionBuild.hash(bytes) == ticket.receipt.artifactDigest,
              let source = String(data: bytes, encoding: .utf8) else { throw Failure.invalidArtifact }
        let cache = ticket.capabilities.contains(MacOSReviewedRaycastCache.capability)
        let localStorage = ticket.capabilities.contains(MacOSReviewedRaycastLocalStorage.capability)
        let storageSeed: MacOSReviewedViewSession.StorageSeed?
        if cache || localStorage {
            guard let storage, ticket.isCurrent() else { throw Failure.rejected }
            let staged = try storage.read(for: ticket, cache: cache, localStorage: localStorage)
            storageSeed = .init(cache: staged.cache, localStorage: staged.localStorage)
        } else {
            storageSeed = nil
        }
        let preferencesJSON: String?
        if ticket.capabilities.contains(MacOSNoViewCapabilities.preferences) {
            preferencesJSON = try String(decoding: JSONEncoder().encode(ticket.launchContext.macOSPreferences(includeSecrets: false)), as: UTF8.self)
        } else { preferencesJSON = nil }
        let hosts = MacOSReviewedRaycastCommand.entry(forCommandID: ticket.commandID)?.networkHosts ?? []
        let transport: MacOSReviewedHTTP? = !ticket.capabilities.isDisjoint(with: [MacOSReviewedHTTP.capability, MacOSReviewedHTTP.writeCapability])
            ? network ?? (hosts.isEmpty ? nil : .init(hosts: hosts)) : nil
        let virtualScope: MacOSReviewedSQLiteReferenceController.Scope?
        if presentation.sqliteVirtualReference != nil {
            guard ticket.launchContext.mode == .view,
                  ticket.capabilities.contains(MacOSReviewedViewSession.selectedSQLite),
                  let installation = UUID(uuidString: ticket.installation.id) else { throw Failure.rejected }
            virtualScope = .init(installationID: installation, commandID: ticket.commandID,
                                 invocationID: ticket.id, generation: ticket.installation.generation)
        } else {
            virtualScope = nil
        }
        let directoryAliases: [MacOSReviewedFileSelection.DirectoryAlias]
        if ticket.launchContext.mode == .view, ticket.capabilities.contains("files.select") {
            directoryAliases = await MainActor.run {
                guard presentation.isVisible(), ticket.isCurrent() else { return [] }
                return presentation.directoryAliases()
            }
            guard directoryAliases.count <= 16 else { throw Failure.rejected }
        } else { directoryAliases = [] }
        let databaseAlias: String?
        if let virtualScope, let controller = presentation.sqliteVirtualReference {
            databaseAlias = await controller.activeAlias(scope: virtualScope)
        } else {
            databaseAlias = nil
        }
        let applicationPaths: Set<String>
        if Self.allowsInitialCatalogue(ticket.launchContext, query: .applications, url: nil),
           ticket.allowsEffect("desktop.applications.read"),
           let data = await presentation.desktopQuery(.applications, nil),
           let apps = try? JSONDecoder().decode([[String: String]].self, from: data) {
            applicationPaths = Set(apps.compactMap { $0["path"] }.filter(MacOSReviewedDesktopAction.Interaction.isApplicationPath))
        } else { applicationPaths = [] }
        let artwork = MacOSReviewedViewSession.ArtworkAccess(ticket: ticket, network: transport, applicationPaths: applicationPaths)
        let broker = MacOSReviewedDataBroker(transport: transport,
            allowVirtualSQLiteNames: virtualScope != nil, fileAuthorized: { ticket.allowsEffect("files.selection.read") },
            localName: localApproval(ticket), unixHTTP: unixApproval(ticket),
            socketOpen: { destination, address, protocols, allowed in
                try await MacOSReviewedSocketTransport.open(destination: destination, address: address,
                                                            protocols: protocols, authorized: allowed)
            },
            writeAuthorized: { ticket.allowsEffect(MacOSReviewedHTTP.writeCapability) },
            authenticationAuthorized: { ticket.allowsEffect(MacOSReviewedHTTP.authenticationCapability) }) {
            ticket.allowsEffect(MacOSReviewedHTTP.capability)
        }
        defer { broker.stop() }
        let process = MacOSOwnedHelperProcess()
        #if KEYLANE_LOCAL_STORE_TEST
        process.processLease = TrialProcesses.lease(ticket)
        broker.trialFetch = TrialFetch.lease(ticket)
        process.viewFetchEnabled = broker.trialFetch != nil
        #endif
        let committedFrame = OSAllocatedUnfairLock(initialState: -1)
        do {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result {
                        let helper = try verifiedHelper()
                        guard ticket.consumeForStart() else { throw Failure.rejected }
                        try ticket.prepareInstallationPaths(storage: storage)
                        #if KEYLANE_LOCAL_STORE_TEST
                        let editorSnapshot = TrialEditorRecents.snapshot(ticket: ticket)
                        #else
                        let editorSnapshot: [String: String]? = nil
                        #endif
                        try MacOSReviewedViewSession.run(helper: helper, source: source, process: process,
                            timeout: Self.viewSessionTimeout(ticket.launchContext), ownership: ownership?.descriptor,
                            capabilities: presentation.aiAsk != nil && ticket.launchContext.mode == .view
                                ? ticket.capabilities : ticket.capabilities.subtracting([MacOSReviewedAIAsk.capability]),
                            storage: storageSeed, assets: ticket.launchContext.packagedAssets, launch: ticket.launchContext, applicationPaths: applicationPaths.sorted(), editorSnapshot: editorSnapshot, identity: environment(for: ticket), preferencesJSON: preferencesJSON, virtualSQLite: virtualScope != nil, databaseAlias: databaseAlias, directoryAliases: directoryAliases,
                            timerTicket: Self.viewTimerTicket(ticket), broker: broker, mailbox: presentation.mailbox, isCurrent: { ticket.isCurrent() },
                            canAdvance: { index in committedFrame.withLock { $0 == index } },
                            publish: { snapshot, revision in
                                let writes = snapshot.storageWrites
                                let effects = snapshot.effects ?? []
                                let (outputs, granted) = try MacOSNoViewCapabilities.validate(.init(effects: effects), ticket: ticket)
                                let storageGrants = writes.requiredCapabilities
                                var required = granted.union(storageGrants).union([MacOSReviewedViewSession.capability])
                                if !snapshot.diagnostics.isEmpty { required.insert(MacOSNoViewCapabilities.diagnostics) }
                                if virtualScope != nil { required.insert(MacOSReviewedViewSession.selectedSQLite) }
                                Task { @MainActor in
                                    do {
                                        let preparedVirtualRoutes: [Int: @Sendable () async -> MacOSReviewedDataBroker.Reply]
                                        if let scope = virtualScope, let controller = presentation.sqliteVirtualReference {
                                            let requests = snapshot.dataRequests ?? []
                                            try broker.validate(requests)
                                            preparedVirtualRoutes = try MacOSReviewedSQLiteBrokerRoute.prepareFrame(
                                                controller: controller, scope: scope, requests: requests, revision: revision,
                                                bindScope: presentation.bindSQLiteVirtualScope,
                                                isVisible: { presentation.isVisible() },
                                                isAuthorized: { ticket.allowsEffect(MacOSReviewedViewSession.selectedSQLite) })
                                        } else { preparedVirtualRoutes = [:] }
                                        try ticket.commitMacOSEffects(required) {
                                            var desktop: [(MacOSReviewedDesktopAction, URL?)] = []
                                            guard try presentation.publishIfVisible(snapshot, revision, commit: {
                                                if ticket.launchContext.mode == .view, outputs.contains(where: { if case .copy = $0 { true } else { false } }) {
                                                    guard snapshot.allowsDesktopAction else { throw Failure.rejected }
                                                }
                                                for case .desktop(let action) in outputs {
                                                    guard snapshot.allowsDesktopAction, desktop.isEmpty else { throw Failure.rejected }
                                                    let url = action.target.flatMap {
                                                        action.kind == .browser
                                                            ? MacOSReviewedViewSession.ArtworkAccess.webLink($0)
                                                            : presentation.resolveFile($0)
                                                    }
                                                    guard action.target == nil || url != nil else { throw Failure.rejected }
                                                    desktop.append((action, url))
                                                }
                                                let requests = snapshot.dataRequests ?? []
                                                try broker.validate(requests)
                                                if !storageGrants.isEmpty {
                                                    guard let storage else { throw Failure.rejected }
                                                    try storage.write(cache: writes.cache, localStorage: writes.localStorage, for: ticket)
                                                }
                                                var scheduledInteraction = false
                                                var scheduledAI = false
                                                try broker.accept(requests, sqlite: { request in
                                                    guard ticket.launchContext.mode == .view,
                                                          ticket.capabilities.contains(MacOSReviewedViewSession.selectedSQLite),
                                                          let token = request.url, let statement = request.statement else { return nil }
                                                    if !MacOSReviewedFileSelection.isToken(token) {
                                                        return preparedVirtualRoutes[request.id]
                                                    }
                                                    guard let read = presentation.prepareSQLite(token) else { return nil }
                                                    return {
                                                        let id = request.id
                                                        guard let database = await MacOSReviewedFileSelection.readSQLiteIfCurrent(
                                                            isCurrent: { presentation.isSQLiteSelectionCurrent(token) },
                                                            isAuthorized: { ticket.allowsEffect(MacOSReviewedViewSession.selectedSQLite) },
                                                            read: read
                                                        ) else { return .init(id: id, error: "unavailable") }
                                                        return .init(id: id, sqlite: .init(database: database, statement: statement))
                                                    }
                                                }, aiAsk: { request in
                                                    guard !scheduledAI, snapshot.allowsAIAsk, ticket.launchContext.mode == .view,
                                                          ticket.capabilities.contains(MacOSReviewedAIAsk.capability),
                                                          let provider = presentation.aiAsk, let prompt = request.prompt else { return nil }
                                                    scheduledAI = true
                                                    return {
                                                        do {
                                                            let answer = try await provider.ask(prompt, modelSelector: request.modelSelector, commandID: ticket.commandID,
                                                                installation: ticket.installation, isCurrent: { ticket.allowsEffect(MacOSReviewedAIAsk.capability) },
                                                                isVisible: { presentation.isVisible() })
                                                            return .init(id: request.id, status: 200, headers: [:], body: Data(answer.text.utf8),
                                                                         url: "reviewed-ai", publication: answer.isCurrent)
                                                        } catch MacOSReviewedAIAsk.Failure.modelUnavailable {
                                                            return .init(id: request.id, error: "model-unavailable")
                                                        } catch {
                                                            return .init(id: request.id, error: "unavailable")
                                                        }
                                                    }
                                                }, interaction: { request in
                                                    guard !scheduledInteraction, desktop.isEmpty,
                                                          ticket.launchContext.mode == .view,
                                                          let interaction = MacOSReviewedDesktopAction.Interaction(method: request.method, payload: request.url),
                                                          ticket.capabilities.contains(interaction.capability) else { return nil }
                                                    if case .oauthAuthorize = interaction {
                                                        // A view may request login on mount, before the first action.
                                                        guard Self.canSignIn(ticket.launchContext.invocation) else { return nil }
                                                    } else if !snapshot.allowsDesktopAction { return nil }
                                                    if case .launchApplication(let path, let opener) = interaction {
                                                        guard applicationPaths.contains(path),
                                                              opener.map(applicationPaths.contains) ?? true else { return nil }
                                                    }
                                                    let id = request.id
                                                    if case .operation(let operation) = interaction,
                                                       operation.copyAction == true && !snapshot.allowsCopyAction { return nil }
                                                    if case .operation(let operation) = interaction,
                                                       operation.kind != .browser, let target = operation.target,
                                                       presentation.resolveFile(target) == nil {
                                                        return { .init(id: id, error: "unavailable") }
                                                    }
                                                    scheduledInteraction = true
                                                    return {
                                                        let current: @Sendable () -> Bool = { ticket.allowsEffect(interaction.capability) }
                                                        guard current(), !Task.isCancelled,
                                                              let data = await presentation.desktopInteraction(interaction, current),
                                                              current(), !Task.isCancelled, data.count <= 16 * 1024
                                                        else { return .init(id: id, error: "unavailable") }
                                                        return .init(id: id, status: 200, headers: [:], body: data, url: "desktop")
                                                    }
                                                }, fileRead: { request in
                                                    guard snapshot.allowsDesktopAction, ticket.launchContext.mode == .view,
                                                          ticket.capabilities.contains("files.selection.read"),
                                                          let token = request.url else { return nil }
                                                    return presentation.prepareFileRead(token)
                                                }) { request in
                                                    guard ticket.launchContext.mode == .view,
                                                          let query = request.method.flatMap(MacOSReviewedDesktopAction.Query.init(rawValue:)),
                                                          query != .readFile, ticket.capabilities.contains(query.capability),
                                                          snapshot.allowsDesktopAction || Self.allowsInitialCatalogue(ticket.launchContext, query: query, url: request.url) else { return .init(id: request.id, error: "denied") }
                                                    let url = request.url.flatMap(presentation.resolveFile)
                                                    let limit = Self.allowsInitialCatalogue(ticket.launchContext, query: query, url: request.url)
                                                        ? 64 * 1024 : 16 * 1024
                                                    guard request.url == nil || url != nil,
                                                          let data = presentation.desktopQuery(query, url), data.count <= limit
                                                    else { return .init(id: request.id, error: "unavailable") }
                                                    return .init(id: request.id, status: 200, headers: [:], body: data, url: "desktop")
                                                }
                                                if revision == 0 { presentation.publishArtwork(artwork) }
                                            }) else { process.cancel(); return }
                                            if !snapshot.diagnostics.isEmpty {
                                                snapshot.diagnostics.forEach { $0.log() }
                                                deliver?(.diagnostics(installationID: ticket.installation.id,
                                                                      generation: ticket.installation.generation,
                                                                      samples: snapshot.diagnostics))
                                            }
                                            MacOSNoViewCapabilities.$navigationCommitted.withValue(true) {
                                                for effect in outputs {
                                                    if case .desktop = effect { continue }
                                                    // View searches belong to the published visit, never the saved root query.
                                                    if case .clearSearch(let forceScroll) = effect, let clear = presentation.clearSearch {
                                                        if presentation.isVisible() { clear(revision, forceScroll) }
                                                        continue
                                                    }
                                                    deliver?(effect)
                                                }
                                                for (action, url) in desktop {
                                                    presentation.desktop(action, url, { ticket.isCurrent() })
                                                }
                                            }
                                            committedFrame.withLock { $0 = revision }
                                        }
                                    } catch {
                                        process.cancel(reporting: error)
                                    }
                                }
                            })
                    })
                }
            }
        } onCancel: {
            broker.stop()
            process.cancel()
        }
        } catch {
            if let scope = virtualScope, let controller = presentation.sqliteVirtualReference {
                await controller.revoke(scope: scope)
            }
            throw error
        }
        if let scope = virtualScope, let controller = presentation.sqliteVirtualReference {
            await controller.revoke(scope: scope)
        }
        try Task.checkCancellation()
    }

    func environment(for ticket: StoreGuestRunTicket) -> [String: String] {
        var environment: [String: String] = [:]
        let prefix = "extension:raycast:"
        if ticket.commandID.hasPrefix(prefix) {
            let parts = ticket.commandID.dropFirst(prefix.count).split(separator: "/")
            if parts.count == 3 {
                environment = ["ownerOrAuthorName": String(parts[0]), "extensionName": String(parts[1]),
                               "entryPointName": String(parts[2])]
            }
        }
        if let directories = storage?.directories(for: ticket) {
            environment["assetsPath"] = directories.assets.path
            environment["supportPath"] = directories.support.path
        }
        environment["raycastVersion"] = hostVersion
        if let display = MacOSNoViewCapabilities.displayPreferences {
            environment["appearance"] = display.appearance.rawValue
            environment["textSize"] = display.textSize.rawValue
        }
        return environment
    }

    private struct DesktopFrame: Decodable {
        let id: Int?
        let method: String?
        let payload: String?
        let result: MacOSNoViewCapabilities.Response?
    }

    private func runDesktopCommand(process: MacOSOwnedHelperProcess, helper: URL, request: Data, ticket: StoreGuestRunTicket,
                                   grants: Set<String>, desktop: @escaping MacOSNoViewCapabilities.Desktop) throws -> Data {
        let reply = OSAllocatedUnfairLock(initialState: Optional<(data: Data, containsText: Bool)>.none)
        var pending: Task<Void, Never>?
        defer { pending?.cancel() }
        var sequence = 0
        let transformsText = MacOSClipboardTextTransform.applies(to: grants)
        var acceptedTextSnapshot = false
        #if KEYLANE_LOCAL_STORE_TEST
        var offeredToast = false
        #endif
        var attemptedSources = Set<MacOSClipboardTextTransform.Source>()
        var attemptedWrite = false
        var final: Data?
        _ = try process.run(helper: helper, input: request + Data([10]), timeout: .seconds(grants.contains("oauth.authorize") ? 180 : max(45, (ticket.launchContext.timerWindowSeconds ?? 0) + 5)), outputLimit: 384 * 1024,
                            ownership: ownership?.descriptor, frameInputLimit: 32 * 1024,
                            arguments: ["--reviewed-no-view-desktop"], nextFrame: { data in
            guard ticket.isCurrent(), final == nil else { throw Failure.rejected }
            let frame = try JSONDecoder().decode(DesktopFrame.self, from: data)
            if frame.result != nil {
                guard frame.id == nil, frame.method == nil, frame.payload == nil,
                      let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      Set(object.keys) == ["result"], let result = object["result"] else { throw Failure.rejected }
                final = try JSONSerialization.data(withJSONObject: result)
                return .finish
            }
            guard let id = frame.id, id == sequence + 1, id <= 8,
                  frame.method != nil else { throw Failure.rejected }
            #if KEYLANE_LOCAL_STORE_TEST
            if frame.method == "toastAction" {
                guard !offeredToast, grants.contains(MacOSNoViewCapabilities.toast), let deliver,
                      let payload = frame.payload else { throw Failure.rejected }
                let offer = try TrialToastOffer(payload, owner: ticket.id)
                sequence = id
                offeredToast = true
                let consumed = OSAllocatedUnfairLock(initialState: false)
                pending = Task { @MainActor in
                    let choose: @MainActor @Sendable (Int) -> Void = { slot in
                        guard consumed.withLock({ value in defer { value = true }; return !value }) else { return }
                        let choice = ticket.isCurrent() ? offer.accepted(slot) : 0
                        reply.withLock { value in
                            if value == nil { value = (Data("\"\(choice)\"\n".utf8), false) }
                        }
                    }
                    do {
                        try ticket.commitMacOSEffects([MacOSNoViewCapabilities.toast]) {
                            deliver(.interactiveToast(ticket.id, offer.toast, offer.primary, offer.secondary, choose))
                        }
                        try await Task.sleep(for: .seconds(9))
                        choose(0)
                    } catch { if !Task.isCancelled { choose(0) } }
                }
                return .wait
            }
            #endif
            guard let action = MacOSReviewedDesktopAction.Interaction(method: frame.method, payload: frame.payload),
                  grants.contains(action.capability) else { throw Failure.rejected }
            if case .oauthAuthorize = action {
                guard Self.canSignIn(ticket.launchContext.invocation),
                      MacOSNoViewCapabilities.signIn.contains(action.capability) else { throw Failure.rejected }
            }
            let transformSource = MacOSClipboardTextTransform.source(of: action)
            if transformsText {
                if let transformSource {
                    guard !acceptedTextSnapshot, !attemptedWrite, attemptedSources.insert(transformSource).inserted
                    else { throw Failure.rejected }
                }
                if case .operation(let operation) = action, [.copy, .paste].contains(operation.kind) {
                    guard acceptedTextSnapshot, !attemptedWrite, MacOSClipboardTextTransform.isPlainWrite(operation)
                    else { throw Failure.rejected }
                    attemptedWrite = true
                }
            }
            sequence = id
            pending = Task { @MainActor in
                let current: @Sendable () -> Bool = { ticket.allowsEffect(action.capability) }
                let result = current() && !Task.isCancelled ? await desktop(action, current) : nil
                let accepted = current() && !Task.isCancelled ? result.flatMap { $0.count <= 8 * 1024 ? $0 : nil } : nil
                let message = (try? JSONEncoder().encode(accepted.map { String(decoding: $0, as: UTF8.self) })) ?? Data("null".utf8)
                let containsText = transformSource.flatMap { source in
                    accepted.map { MacOSClipboardTextTransform.containsText($0, from: source) }
                } ?? false
                reply.withLock { $0 = (message + Data([10]), containsText) }
            }
            return .wait
        }, pollFrame: {
            guard ticket.isCurrent() else { throw Failure.rejected }
            guard let response = reply.withLock({ value in defer { value = nil }; return value }) else { return .wait }
            pending?.cancel()
            pending = nil
            acceptedTextSnapshot = acceptedTextSnapshot || response.containsText
            return .send(response.data)
        })
        guard let final else { throw Failure.rejected }
        return final
    }

    static func canSignIn(_ input: MacOSReviewedCommandLifecycle.Input) -> Bool {
        input.type == .userInitiated && !input.forwarded
    }

    static func desktopGrants(commandID: String, capabilities: Set<String>, foreground: Bool) throws -> Set<String> {
        let available = capabilities.intersection(MacOSReviewedDesktopAction.Interaction.noViewCapabilities
            .union(MacOSNoViewCapabilities.signIn))
        if commandID == MacOSReviewedUnixTimestamp.currentCommandID {
            // This reviewed command promises a copy receipt. Do not silently
            // fall back to the historical fire-and-forget presentation.
            guard foreground, available == [MacOSNoViewCapabilities.clipboard] else { throw Failure.rejected }
            return available
        }
        return foreground && !available.isSubset(of: [MacOSNoViewCapabilities.clipboard]) ? available : []
    }

    private static var feedbackGrants: Set<String> {
        [MacOSNoViewCapabilities.toast, MacOSNoViewCapabilities.liveToast]
    }

    private struct FeedbackFrame: Decodable {
        let id: Int?
        let toast: String?
        let result: MacOSNoViewCapabilities.Response?
    }

    private func runLiveFeedback(process: MacOSOwnedHelperProcess, helper: URL, request: Data,
                                 ticket: StoreGuestRunTicket, deliver: @escaping MacOSNoViewCapabilities.Presenter) throws -> Data {
        let reply = OSAllocatedUnfairLock(initialState: Optional<Data>.none)
        var pending: Task<Void, Never>?
        defer { pending?.cancel() }
        var state = RaycastStoreToastState()
        var sequence = 0
        var final: Data?
        _ = try process.run(helper: helper, input: request + Data([10]), timeout: .seconds(5), outputLimit: 240 * 1024,
                            ownership: ownership?.descriptor, frameInputLimit: 16,
                            arguments: ["--reviewed-no-view-feedback"], nextFrame: { data in
            guard ticket.isCurrent(), final == nil else { throw Failure.rejected }
            let frame = try JSONDecoder().decode(FeedbackFrame.self, from: data)
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.rejected }
            if let result = frame.result {
                guard Set(object.keys) == ["result"], !result.effects.contains(where: { $0.kind == .toast }),
                      let payload = object["result"] else { throw Failure.rejected }
                final = try JSONSerialization.data(withJSONObject: payload)
                return .finish
            }
            guard Set(object.keys) == ["id", "toast"], let id = frame.id, id == sequence + 1, id <= 8,
                  let event = frame.toast, event.utf8.count <= 4096 else { throw Failure.rejected }
            sequence = id
            let presentation: RaycastStoreToastState.Presentation?
            let operation = (try JSONSerialization.jsonObject(with: Data(event.utf8)) as? [String: Any])?["operation"] as? String
            if operation == "hide" {
                try state.withdraw(event, from: ticket.id)
                presentation = nil
            } else {
                presentation = try state.apply(event, from: ticket.id)
            }
            pending = Task { @MainActor in
                let accepted: Bool
                do {
                    try ticket.commitMacOSEffects(Self.feedbackGrants) {
                        deliver(.liveToast(ticket.id, presentation, starts: operation == "show"))
                    }
                    accepted = true
                } catch { accepted = false }
                reply.withLock { $0 = Data(accepted ? "true\n".utf8 : "false\n".utf8) }
            }
            return .wait
        }, pollFrame: {
            guard ticket.isCurrent() else { throw Failure.rejected }
            guard let data = reply.withLock({ value in defer { value = nil }; return value }) else { return .wait }
            pending = nil
            return .send(data)
        })
        guard let final else { throw Failure.rejected }
        return final
    }

    package func run(bytes: Data, ticket: StoreGuestRunTicket) async throws {
        let wantsLiveFeedback = ticket.capabilities.contains(MacOSNoViewCapabilities.liveToast)
        guard !wantsLiveFeedback || ticket.launchContext.invocation.type == .userInitiated else { throw Failure.rejected }
        do {
            try await runCommand(bytes: bytes, ticket: ticket, liveFeedback: wantsLiveFeedback)
            if wantsLiveFeedback {
                await MainActor.run {
                    let keepFinal = ticket.isCurrent() && !Task.isCancelled
                    let settings = keepFinal ? MacOSNoViewCapabilities.FeedbackSettingsLink.reviewed(
                        commandID: ticket.commandID, installation: ticket.installation,
                        grants: ticket.capabilities, invocation: ticket.launchContext.invocation) : nil
                    deliver?(.finishLiveToast(ticket.id, keepFinal: keepFinal, settings: settings))
                }
            }
        } catch {
            if wantsLiveFeedback { await MainActor.run { deliver?(.finishLiveToast(ticket.id, keepFinal: false)) } }
            throw error
        }
    }

    /// Internal opt-in for a reviewed caller; ordinary Launcher dispatch remains unchanged.
    package func runGuardedBootstrap(bytes: Data, ticket: StoreGuestRunTicket, capability: String) async throws {
        guard ticket.launchContext.mode == .noView, !ticket.capabilities.contains(MacOSNoViewCapabilities.liveToast),
              ticket.capabilities.contains(capability), !capability.isEmpty else { throw Failure.rejected }
        try await runCommand(bytes: bytes, ticket: ticket, liveFeedback: false, bootstrapCapability: capability)
    }

    static func decodeResultFrame(_ frame: Data) throws -> Data {
        guard frame.count <= 192 * 1024 + 32,
              let object = try JSONSerialization.jsonObject(with: frame) as? [String: Any],
              Set(object.keys) == ["result"], let value = object["result"] as? [String: Any] else {
            throw Failure.rejected
        }
        let decoded = try JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes])
        guard decoded.count <= 192 * 1024 else { throw Failure.rejected }
        return decoded
    }

    /// Receives only the helper's final bounded result frame; all bootstrap frames are ticket-guarded.
    static func runBootstrapProcess(process: MacOSOwnedHelperProcess, helper: URL, request: Data,
                                    ticket: StoreGuestRunTicket, capability: String, ownership: Int32?) throws -> Data {
        var sender = try BootstrapFrames.Sender(request)
        guard let first = sender.next() else { throw Failure.rejected }
        var result: Data?, queuedCommit = false
        let callbacks = MacOSOwnedHelperProcess.Duplex(ticket: ticket, capability: capability, receive: { frame in
            guard queuedCommit, result == nil else { throw Failure.rejected }
            result = try decodeResultFrame(frame)
            return .finish
        }, poll: {
            guard let frame = sender.next() else { return .wait }
            if frame == Data("E\n".utf8) { queuedCommit = true }
            return .send(frame)
        })
        _ = try process.run(helper: helper, input: first, timeout: .seconds(5), outputLimit: 192 * 1024 + 32,
                            ownership: ownership, frameInputLimit: 512,
                            arguments: ["--reviewed-no-view-bootstrap"], duplex: callbacks)
        guard ticket.isCurrent(), let result else { throw Failure.rejected }
        return result
    }

    private func runCommand(bytes: Data, ticket: StoreGuestRunTicket, liveFeedback: Bool, bootstrapCapability: String? = nil) async throws {
        guard !bytes.isEmpty, bytes.count <= 4 * 1024 * 1024,
              MacOSExtensionBuild.hash(bytes) == ticket.receipt.artifactDigest else { throw Failure.invalidArtifact }
        guard canDeliver(capabilities: ticket.capabilities),
              let source = String(data: bytes, encoding: .utf8) else { throw Failure.rejected }
        let canRead = ticket.capabilities.contains(MacOSNoViewCapabilities.preferences)
        let values = canRead ? try ticket.launchContext.macOSPreferences(
            includeSecrets: ticket.capabilities.contains(MacOSNoViewCapabilities.secretPreferences)) : [:]
        let fields = canRead ? try ticket.launchContext.validatedPreferenceFields() : []
        let restricted = Set(fields.compactMap { field -> String? in
            if field.type == "password", !ticket.capabilities.contains(MacOSNoViewCapabilities.secretPreferences) {
                return field.name
            }
            if ["file", "directory", "appPicker"].contains(field.type),
               !ticket.capabilities.contains(MacOSNoViewCapabilities.selectedPreferences) { return field.name }
            return nil
        })
        let environment = environment(for: ticket)
        let canUseCache = ticket.capabilities.contains(MacOSReviewedRaycastCache.capability)
        let canUseStorage = ticket.capabilities.contains(MacOSReviewedRaycastLocalStorage.capability)
        let canUseSupport = ticket.capabilities.contains(MacOSReviewedRaycastAssets.supportCapability)
        let snapshots: (cache: String?, localStorage: String?, supportFiles: [String: Data]?,
              supportMetadata: [String: SupportFileAttributes]?)
        if canUseCache || canUseStorage || canUseSupport {
            guard let storage, ticket.isCurrent() else { throw Failure.rejected }
            snapshots = try storage.read(for: ticket, cache: canUseCache, localStorage: canUseStorage, support: canUseSupport)
        } else {
            snapshots = (nil, nil, nil, nil)
        }
        let foregroundDesktop = ticket.launchContext.invocation.type == .userInitiated ? MacOSNoViewCapabilities.desktop : nil
        let interactiveGrants = Self.canSignIn(ticket.launchContext.invocation)
            ? ticket.capabilities : ticket.capabilities.subtracting(MacOSNoViewCapabilities.signIn)
        var interactiveDesktop = try Self.desktopGrants(commandID: ticket.commandID, capabilities: interactiveGrants,
                                                   foreground: foregroundDesktop != nil)
        #if KEYLANE_LOCAL_STORE_TEST
        if ticket.launchContext.isLocalTrialCommand, foregroundDesktop != nil, !liveFeedback,
           bootstrapCapability == nil, deliver != nil, Self.canSignIn(ticket.launchContext.invocation),
           ticket.capabilities.contains(MacOSNoViewCapabilities.toast) {
            interactiveDesktop.insert(MacOSNoViewCapabilities.toast)
        }
        #endif
        let desktopGrants = interactiveDesktop
        guard !liveFeedback || (desktopGrants.isEmpty && Self.feedbackGrants.isSubset(of: ticket.capabilities) && deliver != nil)
        else { throw Failure.rejected }
        guard bootstrapCapability == nil || desktopGrants.isEmpty else { throw Failure.rejected }
        #if KEYLANE_LOCAL_STORE_TEST
        let fetch = TrialFetch.lease(ticket)
        let commandSource = fetch == nil ? source : TrialFetch.source + source
        #else
        let commandSource = source
        #endif
        let request = try JSONEncoder().encode(MacOSNoViewCapabilities.Request(
            cacheSnapshot: snapshots.cache, localStorageSnapshot: snapshots.localStorage,
            source: commandSource, environment: environment, arguments: ticket.launchContext.arguments,
            preferences: values.filter { !restricted.contains($0.key) },
            preferenceFields: fields.filter { !restricted.contains($0.name) },
            packagedAssets: ticket.capabilities.contains(MacOSReviewedRaycastAssets.capability) ? ticket.launchContext.packagedAssets : nil,
            sqlite: ticket.capabilities.contains(MacOSNoViewCapabilities.sqlite) ? true : nil,
            supportFiles: snapshots.supportFiles, supportMetadata: snapshots.supportMetadata,
            toast: ticket.capabilities.contains(MacOSNoViewCapabilities.toast),
            shortTimers: ticket.capabilities.contains(MacOSNoViewCapabilities.timers) &&
                (foregroundDesktop != nil || ticket.launchContext.mode == .noView && ticket.launchContext.isLocalTrialCommand) ? true : nil,
            timerWindowSeconds: ticket.capabilities.contains(MacOSNoViewCapabilities.timers) ? ticket.launchContext.timerWindowSeconds : nil,
            liveToast: liveFeedback ? true : nil,
            clipboard: ticket.capabilities.contains(MacOSNoViewCapabilities.clipboard)
                && ticket.commandID != MacOSReviewedUnixTimestamp.currentCommandID
                && !MacOSClipboardTextTransform.applies(to: ticket.capabilities),
            closeWindow: ticket.capabilities.contains(MacOSNoViewCapabilities.closeWindow),
            clearSearch: ticket.capabilities.contains(MacOSNoViewCapabilities.clearSearch),
            popToRoot: ticket.capabilities.contains(MacOSNoViewCapabilities.popToRoot),
            openPreferences: ticket.capabilities.contains(MacOSNoViewCapabilities.openPreferences),
            diagnostics: ticket.capabilities.contains(MacOSNoViewCapabilities.diagnostics),
            processIdentity: ticket.capabilities.contains(MacOSNoViewCapabilities.processIdentity) ? true : nil,
            osProfile: ticket.capabilities.contains(MacOSNoViewCapabilities.osProfile) ? true : nil,
            osCPU: ticket.capabilities.contains(MacOSNoViewCapabilities.osCPU) ? true : nil,
            osInterfaces: ticket.capabilities.contains(MacOSNoViewCapabilities.osInterfaces) ? true : nil,
            osMetrics: ticket.capabilities.contains(MacOSNoViewCapabilities.osMetrics) ? true : nil,
            invocation: ticket.launchContext.invocation,
            commandLaunch: ticket.capabilities.contains(MacOSNoViewCapabilities.commandLaunch),
            commandMetadata: ticket.capabilities.contains(MacOSNoViewCapabilities.commandMetadata),
            desktopGrants: desktopGrants.isEmpty ? nil : desktopGrants.sorted()))
        guard request.count <= 8 * 1024 * 1024 else { throw Failure.rejected }
        let process = MacOSOwnedHelperProcess()
        #if KEYLANE_LOCAL_STORE_TEST
        process.trialFetch = fetch
        process.processLease = TrialProcesses.lease(ticket)
        #endif
        let output = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result {
                        let helper = try verifiedHelper()
                        guard ticket.consumeForStart() else { throw Failure.rejected }
                        try ticket.prepareInstallationPaths(storage: storage, support: snapshots.supportFiles)
                        if let capability = bootstrapCapability {
                            return try Self.runBootstrapProcess(process: process, helper: helper, request: request,
                                                                ticket: ticket, capability: capability, ownership: ownership?.descriptor)
                        }
                        if liveFeedback, let deliver {
                            return try runLiveFeedback(process: process, helper: helper, request: request, ticket: ticket, deliver: deliver)
                        }
                        if let foregroundDesktop, !desktopGrants.isEmpty {
                            return try runDesktopCommand(process: process, helper: helper, request: request, ticket: ticket,
                                                         grants: desktopGrants, desktop: foregroundDesktop)
                        }
                        return try process.run(helper: helper, input: request, timeout: .seconds(5 + (ticket.launchContext.timerWindowSeconds ?? 0)), outputLimit: 192 * 1024,
                                               ownership: ownership?.descriptor)
                    })
                }
            }
        } onCancel: {
            process.cancel()
        }
        try Task.checkCancellation()
        guard ticket.isCurrent() else { throw Failure.rejected }
        let response = try JSONDecoder().decode(MacOSNoViewCapabilities.Response.self, from: output)
        let (presentations, required) = try MacOSNoViewCapabilities.validate(response, ticket: ticket)
        guard presentations.isEmpty || deliver != nil else { throw Failure.rejected }
        if response.cache != nil {
            guard snapshots.cache != nil, let data = response.cache else { throw Failure.rejected }
            try MacOSReviewedRaycastCache.validate(data)
        }
        if let data = response.localStorage {
            guard snapshots.localStorage != nil else { throw Failure.rejected }
            try MacOSReviewedRaycastLocalStorage.validate(data)
        }
        if response.supportFiles != nil || response.supportMetadata != nil {
            guard canUseSupport else { throw Failure.rejected }
            try MacOSReviewedRaycastStorage.validateSupport(response.supportFiles, metadata: response.supportMetadata)
        }
        let diagnostics = response.diagnostics ?? []
        guard diagnostics.count <= 16 else { throw Failure.rejected }
        for diagnostic in diagnostics { try diagnostic.validate() }
        if !presentations.isEmpty || response.cache != nil || response.localStorage != nil || response.supportFiles != nil || !diagnostics.isEmpty {
            var requiredCaps = required
            if !diagnostics.isEmpty { requiredCaps.insert(MacOSNoViewCapabilities.diagnostics) }
            if response.cache != nil { requiredCaps.insert(MacOSReviewedRaycastCache.capability) }
            if response.localStorage != nil { requiredCaps.insert(MacOSReviewedRaycastLocalStorage.capability) }
            if response.supportFiles != nil { requiredCaps.insert(MacOSReviewedRaycastAssets.supportCapability) }
            let commitCapabilities = requiredCaps
            try await MainActor.run {
                try ticket.commitMacOSEffects(commitCapabilities) {
                    if response.cache != nil || response.localStorage != nil || response.supportFiles != nil {
                        guard let storage else { throw Failure.rejected }
                        try storage.write(cache: response.cache, localStorage: response.localStorage, supportFiles: response.supportFiles,
                                          supportMetadata: response.supportMetadata, for: ticket)
                    }
                    diagnostics.forEach { $0.log() }
                    if let deliver {
                        if !diagnostics.isEmpty {
                            deliver(.diagnostics(installationID: ticket.installation.id,
                                                 generation: ticket.installation.generation, samples: diagnostics))
                        }
                        let navigationAllowed = MacOSNoViewCapabilities.allowsNavigation?() == true
                        MacOSNoViewCapabilities.$navigationCommitted.withValue(navigationAllowed) {
                            presentations.forEach(deliver)
                        }
                    }
                }
            }
        }
    }
}

#if KEYLANE_LOCAL_STORE_TEST
extension MacOSRestrictedNoViewDriver {
    /// Local trial only. The caller validates the session before launch and before displaying text.
    func runPrebuilt(source: String) async throws -> String? {
        try Task.checkCancellation()
        let request = try Self.prebuiltRequest(source: source)
        let process = MacOSOwnedHelperProcess()
        let output: Data = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result {
                        try process.run(helper: verifiedHelper(), input: request, timeout: .seconds(5),
                                        outputLimit: 192 * 1024, ownership: ownership?.descriptor)
                    })
                }
            }
        } onCancel: { process.cancel() }
        try Task.checkCancellation()
        return try Self.decodePrebuiltReply(output)
    }

    static func prebuiltRequest(source: String) throws -> Data {
        guard !source.isEmpty, source.utf8.count <= 4 * 1024 * 1024 else { throw Failure.invalidArtifact }
        let request = try JSONEncoder().encode(MacOSNoViewCapabilities.Request(
            cacheSnapshot: nil, localStorageSnapshot: nil, source: source, environment: [:],
            arguments: [:], preferences: [:], preferenceFields: [], packagedAssets: nil,
            supportFiles: nil, toast: true, clipboard: false, closeWindow: false,
            clearSearch: false, popToRoot: false, openPreferences: false, diagnostics: false))
        guard request.count <= 8 * 1024 * 1024 else { throw Failure.rejected }
        return request
    }

    static func decodePrebuiltReply(_ output: Data) throws -> String? {
        guard output.count <= 192 * 1024,
              let object = try JSONSerialization.jsonObject(with: output) as? [String: Any],
              Set(object.keys) == ["effects"], let effects = object["effects"] as? [[String: String]],
              effects.count <= 8 else { throw Failure.rejected }
        var state = RaycastStoreToastState()
        let owner = UUID() // Correlates updates within this reply only.
        var result: String?
        for effect in effects {
            guard Set(effect.keys) == ["kind", "value"], effect["kind"] == "toast",
                  let event = effect["value"], event.utf8.count <= 4096,
                  let fields = try JSONSerialization.jsonObject(with: Data(event.utf8)) as? [String: Any]
            else { throw Failure.rejected }
            if fields["operation"] as? String == "hide" {
                try state.withdraw(event, from: owner)
                result = nil
            } else {
                let toast = try state.apply(event, from: owner)
                result = [toast.title, toast.message].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
            }
        }
        return result
    }
}
#endif

#if KEYLANE_LOCAL_STORE_TEST
struct TrialToastOffer: Sendable {
    let toast: RaycastStoreToastState.Presentation
    let primary: String?
    let secondary: String?

    init(_ payload: String, owner: UUID) throws {
        guard payload.utf8.count <= 8192,
              let fields = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: String],
              Set(fields.keys).isSubset(of: ["event", "primary", "secondary"]),
              let event = fields["event"], fields.count > 1 else { throw RaycastStoreToastState.Failure.denied }
        primary = fields["primary"]
        secondary = fields["secondary"]
        for title in [primary, secondary].compactMap({ $0 }) {
            guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  title.utf8.count <= 128, title.rangeOfCharacter(from: .controlCharacters) == nil
            else { throw RaycastStoreToastState.Failure.denied }
        }
        var state = RaycastStoreToastState()
        toast = try state.apply(event, from: owner)
        guard !toast.isHUD else { throw RaycastStoreToastState.Failure.denied }
    }

    func accepted(_ slot: Int) -> Int {
        if slot == 1 && primary != nil { return 1 }
        if slot == 2 && secondary != nil { return 2 }
        return 0
    }
}
#endif

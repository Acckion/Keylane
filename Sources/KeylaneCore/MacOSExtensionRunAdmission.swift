import Foundation
import os

/// The driver owns one isolated process and returns only after it has exited,
/// including on cancellation. It consumes the ticket before starting the process.
package protocol MacOSExtensionNoViewDriver: Sendable {
    func run(bytes: Data, ticket: StoreGuestRunTicket) async throws
    func runView(bytes: Data, ticket: StoreGuestRunTicket, presentation: MacOSReviewedViewSession.Presentation) async throws
}

extension MacOSExtensionNoViewDriver {
    func runView(bytes: Data, ticket: StoreGuestRunTicket, presentation: MacOSReviewedViewSession.Presentation) async throws {
        throw MacOSExtensionRunAdmission.Failure.unsupportedCommand
    }
}

/// M2 admission for a single host. The composition root must give registry
/// mutations and the dispatcher this same instance.
package final class MacOSExtensionRunAdmission: Sendable {
    package enum Failure: Error, Equatable { case busy, retired, unsupportedCommand, preferencesRequired }

    private final class Lease: Sendable {
        let current = OSAllocatedUnfairLock(initialState: true)
        func retire() { current.withLock { $0 = false } }
    }

    private struct Run: Sendable {
        let ticket: StoreGuestRunTicket
        let lease: Lease
        let task: Task<Void, Error>

        func wait() async throws {
            try await withTaskCancellationHandler {
                try await task.value
                try Task.checkCancellation()
            } onCancel: {
                lease.retire()
                task.cancel()
            }
        }
    }

    private struct Active: Sendable {
        let installationID: UUID
        let generation: UInt64
        let lease: Lease
        let run: Run
    }

    private let active = OSAllocatedUnfairLock<Active?>(initialState: nil)

    /// Revalidates the anchored registry snapshot and opens the sealed command
    /// before admitting work. Admission is serialized with registry quarantine.
    package func start(_ context: RaycastStoreInstallCoordinator.RunContext,
                       profileID: UUID, seal: RaycastStoreArtifactSeal,
                       driver: any MacOSExtensionNoViewDriver) async throws {
        try Task.checkCancellation()
        try await startRequest(context.request, profileID: profileID, seal: seal, driver: driver)
    }

    func startRequest(_ context: RaycastStoreInstallCoordinator.LaunchRequest, profileID: UUID,
                      seal: RaycastStoreArtifactSeal, driver: any MacOSExtensionNoViewDriver) async throws {
        try Task.checkCancellation()
        let run = try await context.registry.withLaunchRequest(context, includeSecrets: true) { installation, trusted, snapshot, signed in
            try Task.checkCancellation()
            guard Self.supports(commandID: context.commandID, trusted: trusted) else { throw Failure.unsupportedCommand }
            guard let command = trusted.manifest.commands.first(where: { $0.id == context.commandID }) else {
                throw Failure.unsupportedCommand
            }
            guard !command.disabledByDefault || (context.input.type == .userInitiated && !context.input.forwarded)
            else { throw Failure.unsupportedCommand }
            let presentation = MacOSReviewedViewSession.presentation
            guard context.input.valid, command.mode == .noView || presentation != nil,
                  context.input.type != .background || command.mode != .view else { throw Failure.unsupportedCommand }
            var launchContext = try Self.launchContext(commandID: context.commandID, trusted: trusted, snapshot: snapshot, arguments: context.arguments)
            launchContext.invocation = context.input
            launchContext.mode = command.mode
            launchContext.refreshIntervalSeconds = command.backgroundIntervalSeconds
            launchContext.destinations = Set(trusted.manifest.commands.filter { !$0.disabledByDefault }.map(\.id))
            #if KEYLANE_LOCAL_STORE_TEST
            launchContext.isLocalTrialCommand = trusted.localArguments[command.id]?.localTextArguments == true
            #endif
            let artifact = try seal.open(signed, installation: installation, commandID: context.commandID)
            let grants = trusted.capabilities(for: context.commandID)
            #if KEYLANE_LOCAL_STORE_TEST
            if grants.contains(TrialEditorRecents.capability) {
                guard trusted.extensionID == MacOSLocalTrialSource.vscode.slug,
                      context.commandID == TrialEditorRecents.command else { throw Failure.unsupportedCommand }
            }
            #endif
            if grants.contains(MacOSReviewedRaycastAssets.capability) {
                if launchContext.isLocalTrialCommand {
                    let assets = artifact.resources.filter { $0.path.hasPrefix("assets/") }
                    launchContext.installationAssets = Dictionary(uniqueKeysWithValues: assets.map { ("/" + $0.path, $0.body) })
                    // The helper wire has stricter limits than the verified on-disk package.
                    launchContext.packagedAssets = try? MacOSReviewedRaycastAssets.contents(assets)
                } else {
                    launchContext.packagedAssets = try MacOSReviewedRaycastAssets.contents(artifact.resources)
                }
            }
            return try self.admit(profileID: profileID, installationID: installation.id,
                                  generation: installation.generation, commandID: context.commandID,
                                  receipt: artifact.receipt, capabilities: grants,
                                  launchContext: launchContext) { ticket in
                if command.mode != .noView, let presentation {
                    try await driver.runView(bytes: artifact.bytes, ticket: ticket, presentation: presentation)
                } else {
                    try await driver.run(bytes: artifact.bytes, ticket: ticket)
                }
            }
        }
        try await run.wait()
    }

    static func supports(commandID: String, trusted: RaycastStoreTrustedDescription) -> Bool {
        guard let command = trusted.manifest.commands.first(where: { $0.id == commandID }) else { return false }
        return supports(command: command, manifest: trusted.manifest, capabilities: trusted.capabilities(for: commandID),
                        localEntry: trusted.localArguments[commandID])
    }

    static func supports(command: RaycastExtensionManifest.Command, manifest: RaycastExtensionManifest,
                         capabilities: Set<String>, localEntry: MacOSReviewedRaycastCommand.Entry? = nil) -> Bool {
        var localContract = false
        #if KEYLANE_LOCAL_STORE_TEST
        if let entry = localEntry, entry.requiresLocalContract {
            guard entry.commandID == command.id, entry.mode == command.mode,
                  MacOSLocalTrialSource.matches(slug: entry.slug, revision: entry.revision, manifest: manifest),
                  MacOSReviewedRaycastCommand.entry(forCommandID: command.id) == nil,
                  !command.disabledByDefault, command.mode != .menuBar || command.arguments.isEmpty,
                  let grants = MacOSReviewedRaycastCommand.localGrants(for: command, manifest: manifest),
                  entry.capabilities == grants,
                  // Previously sealed installations keep their exact capability sets.
                  case let previous = grants.subtracting(MacOSReviewedRaycastCommand.trialRuntimeGrants(command.mode)).subtracting([TrialEditorRecents.capability]),
                  case let preLaunch = command.mode == .view ? grants.subtracting(["desktop.applications.launch", MacOSNoViewCapabilities.closeWindow]) : grants,
                  case let legacy = preLaunch.subtracting(["desktop.applications.read", MacOSNoViewCapabilities.closeWindow, TrialEditorRecents.capability]),
                  capabilities == grants || capabilities == preLaunch || capabilities == legacy ||
                    capabilities == legacy.subtracting([MacOSReviewedRaycastAssets.capability]) ||
                    capabilities == legacy.subtracting([MacOSReviewedRaycastCache.capability]) ||
                    capabilities == legacy.subtracting([MacOSReviewedRaycastAssets.capability, MacOSReviewedRaycastCache.capability]) ||
                    capabilities == previous ||
                    capabilities == previous.subtracting(["oauth.authorize", "storage.request"]),
                  let contract = MacOSReviewedRaycastCommand.localTextContract(command.arguments),
                  entry.argumentNames == contract.names, entry.argumentCount == contract.count else { return false }
            localContract = true
        }
        #endif
        if capabilities.contains(MacOSNoViewCapabilities.sqlite) && !capabilities.contains(MacOSReviewedRaycastAssets.capability) {
            return false
        }
        if command.mode == .menuBar && capabilities.contains(MacOSNoViewCapabilities.timers) { return false }
        if command.mode == .view || command.mode == .menuBar {
            return MacOSReviewedViewSession.canRun(capabilities)
                && !command.disabledByDefault && (command.mode == .menuBar || command.backgroundIntervalSeconds == nil)
                && (command.arguments.isEmpty || localContract || (command.mode == .view &&
                    MacOSReviewedRaycastCommand.entry(forCommandID: command.id)?.permitsViewArguments(command.arguments) == true))
                && (try? RaycastStorePreferenceSchema(manifest: manifest, commandID: command.id).entries.allSatisfy {
                    if localContract { return true } // localGrants already checked the complete schema and exact grants.
                    if command.mode == .view, command.id == MacOSReviewedIdentifierHistory.commandID {
                        return MacOSReviewedIdentifierHistory.permitsUnusedPreference($0)
                    }
                    if command.mode == .view, capabilities.contains(MacOSNoViewCapabilities.preferences),
                       (MacOSReviewedUnixTimestamp.permitsPreference($0, commandID: command.id) ||
                        MacOSReviewedBatch18.permitsPreference($0, commandID: command.id) ||
                        MacOSReviewedJSONFormat.permitsPreference($0, commandID: command.id)) {
                        return true
                    }
                    return command.mode == .menuBar && capabilities.contains(MacOSNoViewCapabilities.preferences)
                        && ["checkbox", "dropdown", "textfield"].contains($0.field.type)
                }) == true
        }
        guard command.mode == .noView, command.arguments.isEmpty || localContract || MacOSReviewedRaycastCommand.entry(forCommandID: command.id)?.argument != nil,
              (!command.disabledByDefault || MacOSReviewedDefaultOffCommand.supports(command)),
              capabilities.isSubset(of: MacOSNoViewCapabilities.supported),
              let schema = try? RaycastStorePreferenceSchema(manifest: manifest, commandID: command.id) else { return false }
        return schema.entries.isEmpty || (capabilities.contains(MacOSNoViewCapabilities.preferences)
            && schema.entries.allSatisfy {
                if $0.field.type == "password" { return capabilities.contains(MacOSNoViewCapabilities.secretPreferences) }
                if ["file", "directory", "appPicker"].contains($0.field.type) {
                    return capabilities.contains(MacOSNoViewCapabilities.selectedPreferences)
                }
                return ["checkbox", "dropdown", "textfield"].contains($0.field.type)
            })
    }

    static func launchContext(commandID: String, trusted: RaycastStoreTrustedDescription,
                              snapshot: RaycastStorePreferenceSnapshot, arguments: [String: String]? = nil) throws -> StoreGuestLaunchContext {
        var valuesToSend = arguments ?? [:]
        if let arguments {
            if let entry = MacOSReviewedRaycastCommand.entry(forCommandID: commandID) ?? trusted.localArguments[commandID],
               !entry.argumentNames.isEmpty {
                guard entry.orderedArguments(arguments) != nil else { throw Failure.unsupportedCommand }
            } else if !arguments.isEmpty {
                throw Failure.unsupportedCommand
            }
        }
        let schema = try RaycastStorePreferenceSchema(manifest: trusted.manifest, commandID: commandID)
        if schema.entries.isEmpty { return .init(arguments: valuesToSend) }
        // A command preference replaces an extension preference of the same name
        // before required-value checks; settings storage remains separately scoped.
        let commandNames = Set(schema.entries.compactMap { entry -> String? in
            if case .command = entry.id.scope { return entry.id.name }
            return nil
        })
        let effectiveEntries = schema.entries.filter { entry in
            if case .extensionWide = entry.id.scope { return !commandNames.contains(entry.id.name) }
            return true
        }
        var values: [String: StoreGuestLaunchContext.OrdinaryPreference] = [:]
        var passwords: [String: String] = [:]
        for entry in effectiveEntries {
            values.removeValue(forKey: entry.id.name)
            passwords.removeValue(forKey: entry.id.name)
            if entry.field.type == "password" {
                if entry.field.required == true && !snapshot.storedSecretKeys.contains(entry.id) { throw Failure.preferencesRequired }
                if let secret = snapshot.launchSecrets[entry.id] {
                    passwords[entry.id.name] = secret
                } else if !snapshot.storedSecretKeys.contains(entry.id) {
                    // An unset password still travels only through the secret-gated payload.
                    passwords[entry.id.name] = ""
                }
                continue
            }
            guard let value = schema.value(for: entry, snapshot: snapshot) else {
                if entry.field.required == true { throw Failure.preferencesRequired }
                // Runtime fallbacks are ephemeral. Never turn a manifest path into a user selection.
                switch entry.field.type {
                case "appPicker":
                    if trusted.capabilities(for: commandID).isSuperset(of: [MacOSNoViewCapabilities.preferences, MacOSNoViewCapabilities.selectedPreferences]),
                       let hint = entry.field.optionalApplicationHint {
                        values[entry.id.name] = .application(hint)
                    }
                case "checkbox": values[entry.id.name] = .toggle(false)
                case "textfield", "dropdown", "file", "directory": values[entry.id.name] = .text("")
                default: break
                }
                continue
            }
            guard entry.field.accepts(value) else {
                if entry.field.required == true { throw Failure.preferencesRequired }
                continue
            }
            if entry.field.required == true, case .string(let text) = value,
               text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw Failure.preferencesRequired
            }
            switch value {
            case .string(let text): values[entry.id.name] = .text(text)
            case .bool(let toggle): values[entry.id.name] = .toggle(toggle)
            case .application(let application): values[entry.id.name] = .application(application)
            }
        }
        if let arguments, let generator = MacOSReviewedIdentifierGeneration.command(commandID) {
            let base32: Bool
            if case .toggle(let value) = values["base32Encoding"] { base32 = value } else { base32 = false }
            guard let normalized = generator.normalized(arguments, v7Base32: base32) else {
                throw Failure.unsupportedCommand
            }
            valuesToSend = normalized
        }
        let byName = effectiveEntries.reduce(into: [String: RaycastExtensionManifest.Field]()) { fields, entry in
            fields[entry.field.name] = entry.field
        }
        var context = StoreGuestLaunchContext(arguments: valuesToSend, ordinaryPreferences: values,
                                              preferenceFields: byName.values.sorted { $0.name < $1.name })
        _ = try context.validatedPreferenceFields()
        context.passwordValues = passwords
        _ = try context.macOSPreferences(includeSecrets: true)
        return context
    }

    private func admit(profileID: UUID, installationID: UUID, generation: UInt64, commandID: String,
               receipt: StoreRuntimeBridge.Receipt, capabilities: Set<String>, launchContext: StoreGuestLaunchContext,
               operation: @escaping @Sendable (StoreGuestRunTicket) async throws -> Void) throws -> Run {
        try active.withLock { slot in
            guard slot == nil else { throw Failure.busy }
            let lease = Lease()
            let ticket = StoreGuestRunTicket(
                id: UUID(), profileID: profileID, installation: .init(id: installationID.uuidString, generation: generation),
                receipt: receipt, commandID: commandID, capabilities: capabilities, launchContext: launchContext,
                macOSLease: lease.current,
                liveLease: { lease.current.withLock { $0 } }
            )
            let task = Task {
                defer {
                    lease.retire()
                    self.active.withLock { slot in
                        if slot?.run.ticket.id == ticket.id { slot = nil }
                    }
                }
                try Task.checkCancellation()
                guard ticket.isCurrent() else { throw Failure.retired }
                try await withTaskCancellationHandler {
                    try await operation(ticket)
                } onCancel: {
                    lease.retire()
                }
                try Task.checkCancellation()
                guard ticket.isCurrent() else { throw Failure.retired }
            }
            let run = Run(ticket: ticket, lease: lease, task: task)
            slot = .init(installationID: installationID, generation: generation, lease: lease, run: run)
            return run
        }
    }

    package func quarantine(installationID: UUID, before generation: UInt64) {
        retire(installationID: installationID, before: generation)?.cancel()
    }

    package func revoke(installationID: UUID, before generation: UInt64) async {
        guard let task = retire(installationID: installationID, before: generation) else { return }
        task.cancel()
        _ = await task.result
    }

    private func retire(installationID: UUID, before generation: UInt64) -> Task<Void, Error>? {
        active.withLock { slot in
            guard let slot, slot.installationID == installationID, slot.generation < generation else { return nil }
            slot.lease.retire()
            return slot.run.task
        }
    }
}

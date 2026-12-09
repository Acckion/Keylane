import CryptoKit
import Foundation

/// First-party protocol seam. Installing a manifest does not create a tool,
/// grant execution permission or connect an extension to a model.
package actor MacOSReviewedExtensionAITools {
    package struct Declaration: Decodable, Equatable, Sendable {
        package let name: String
        package let title: String
        package let description: String

        package static func parse(_ data: Data) throws -> [Self] {
            struct Manifest: Decodable { let tools: [Declaration]? }
            guard data.count <= 256 * 1024 else { throw AIToolContractError.invalidDefinition }
            let tools = try JSONDecoder().decode(Manifest.self, from: data).tools ?? []
            guard tools.count <= 16, Set(tools.map(\.name)).count == tools.count,
                  tools.allSatisfy({ entry in
                      !entry.name.isEmpty && entry.name.utf8.count <= 64 &&
                      entry.name.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 } &&
                      !entry.title.isEmpty && entry.title.utf8.count <= 256 &&
                      !entry.description.isEmpty && entry.description.utf8.count <= 4096
                  }) else { throw AIToolContractError.invalidDefinition }
            return tools
        }
    }

    package struct Entry: Hashable, Sendable {
        package let installation: UUID
        package let generation: UInt64
        let name: String
        let artifactDigest: String

        package init(installation: UUID, generation: UInt64, name: String, artifactDigest: String) {
            self.installation = installation
            self.generation = generation
            self.name = name
            self.artifactDigest = artifactDigest
        }

        var providerName: String {
            let bytes = SHA256.hash(data: Data((installation.uuidString + "/" + name).utf8))
            return "ext_" + bytes.prefix(20).map { String(format: "%02x", $0) }.joined()
        }
    }

    package struct Offer: Sendable {
        package let entry: Entry
        package let definition: AIToolDefinition
        fileprivate let epoch: UUID
    }

    package struct Approval: Sendable {
        package let offer: Offer
        package let call: AIToolCall
    }

    package enum Failure: Error, Equatable { case denied, busy, timedOut }
    /// A trusted host fixture today. A production executor must terminate and
    /// reap its isolated process when cancelled before it can be registered.
    package typealias Execute = @Sendable ([String: AIToolValue]) async throws -> String
    private struct Registration: Sendable {
        let definition: AIToolDefinition
        let execute: Execute
        var epoch: UUID? = nil
    }
    private struct Active: Sendable {
        let id: UUID
        let entry: Entry
        let task: Task<String, Error>
    }
    private struct Revision: Sendable {
        let generation: UInt64
        let digest: String
    }
    private let deadline: Duration
    private var registrations: [Entry: Registration] = [:]
    private var revisions: [UUID: Revision] = [:]
    private var retired: Set<UUID> = []
    private var active: [UUID: Active] = [:]

    package init(timeout: Duration = .seconds(5)) {
        deadline = min(max(timeout, .milliseconds(1)), .seconds(5))
    }

    package func register(_ entry: Entry, declaration: Declaration, parameters: [AIToolParameter],
                          execute: @escaping Execute) throws {
        guard !retired.contains(entry.installation), entry.name == declaration.name,
              entry.artifactDigest.utf8.count == 64,
              entry.artifactDigest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              entry.generation > 0 else { throw AIToolContractError.invalidDefinition }
        let old = revisions[entry.installation]
        if let old {
            guard old.generation < entry.generation ||
                (old.generation == entry.generation && old.digest == entry.artifactDigest) else {
                throw AIToolContractError.invalidDefinition
            }
        }
        let definition = try AIToolDefinition(name: entry.providerName, title: declaration.title,
            description: declaration.description, parameters: parameters)
        if let old, old.generation < entry.generation {
            registrations = registrations.filter { $0.key.installation != entry.installation }
            active[entry.installation]?.task.cancel()
        }
        guard registrations.keys.filter({ $0.installation == entry.installation }).count < 16,
              !registrations.keys.contains(where: { $0.installation == entry.installation && $0.name == entry.name })
        else { throw AIToolContractError.duplicateTool }
        revisions[entry.installation] = .init(generation: entry.generation, digest: entry.artifactDigest)
        registrations[entry] = .init(definition: definition, execute: execute)
    }

    /// A native, explicit opt-in, not a manifest field. Old offers are invalid
    /// after disable, re-enable, replacement, or uninstall.
    package func setGranted(_ granted: Bool, for entry: Entry) {
        guard var registration = registrations[entry], (registration.epoch != nil) != granted else { return }
        registration.epoch = granted ? UUID() : nil
        registrations[entry] = registration
        if !granted, let running = active[entry.installation], running.entry == entry { running.task.cancel() }
    }

    package func uninstall(_ installation: UUID) {
        retired.insert(installation)
        revisions.removeValue(forKey: installation)
        registrations = registrations.filter { $0.key.installation != installation }
        active[installation]?.task.cancel()
    }

    package func offers(for installation: UUID) -> [Offer] {
        registrations.compactMap { entry, registration in
            guard entry.installation == installation, let epoch = registration.epoch else { return nil }
            return .init(entry: entry, definition: registration.definition, epoch: epoch)
        }.sorted { $0.definition.name < $1.definition.name }
    }

    package func isCurrent(_ offer: Offer) -> Bool { registrations[offer.entry]?.epoch == offer.epoch }

    package func invoke(_ offer: Offer, call: AIToolCall,
                        approve: @Sendable (Approval) async -> Bool = { _ in false }) async throws -> AIToolResult {
        try Task.checkCancellation()
        guard call.name == offer.definition.name, isCurrent(offer) else { throw AIToolContractError.unavailable }
        try offer.definition.validate(call.arguments)
        guard await approve(.init(offer: offer, call: call)) else { throw Failure.denied }
        try Task.checkCancellation()
        guard isCurrent(offer), let registration = registrations[offer.entry] else { throw AIToolContractError.unavailable }
        let installation = offer.entry.installation
        guard active[installation] == nil else { throw Failure.busy }
        let id = UUID(), deadline = self.deadline
        let task = Task {
            try await withThrowingTaskGroup(of: String.self) { group in
                group.addTask {
                    try Task.checkCancellation()
                    return try await registration.execute(call.arguments)
                }
                group.addTask {
                    try await Task.sleep(for: deadline)
                    throw Failure.timedOut
                }
                defer { group.cancelAll() }
                guard let result = try await group.next() else { throw AIToolContractError.invalidResult }
                return result
            }
        }
        active[installation] = .init(id: id, entry: offer.entry, task: task)
        defer { if active[installation]?.id == id { active.removeValue(forKey: installation) } }
        let result = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        try Task.checkCancellation()
        guard isCurrent(offer) else { throw AIToolContractError.unavailable }
        guard result.utf8.count <= 8192 else { throw AIToolContractError.invalidResult }
        return try AIToolResult(text: result)
    }
}

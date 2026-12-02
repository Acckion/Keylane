import Foundation
import KeylaneCore

/// A portable text projection, never the local conversation/attachment encoding.
struct SyncedConversation: Codable {
    struct Model: Codable, Equatable {
        let profileID: UUID
        let endpoint: String
        let model: String
        init(name: String) {
            profileID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
            endpoint = "keylane-sync:unavailable"; model = name
        }
    }
    struct Turn: Codable, Equatable {
        let id: UUID
        let question: String
        let answer: String
        let complete: Bool
    }
    struct Content: Codable, Equatable {
        let model: Model
        let turns: [Turn]
        var instructions: String?
    }
    var syncVersion: Int? = 2
    let id: UUID
    let content: Content
    let title: String
    let updated: Date
    let pinned: Bool
    let archived: Bool
    var projectID: UUID?

    init(record: AIChatRecord, summary: AIChatSummary, projectID: UUID?) {
        id = record.id
        content = Self.portableContent(record)
        title = summary.title; updated = summary.updated; pinned = summary.pinned; archived = summary.archived
        self.projectID = projectID
    }
    static func portableContent(_ record: AIChatRecord) -> Content {
        .init(model: .init(name: record.content.model.model), turns: record.content.turns.map {
            .init(id: $0.id, question: $0.question, answer: $0.answer, complete: $0.complete)
        }, instructions: record.content.instructions)
    }
    func validate(id expected: UUID) throws {
        guard (syncVersion ?? 1) <= 2, (syncVersion ?? 1) >= 1 else { throw SyncError.newerVersion }
        guard id == expected, content.turns.count <= 10_000, Set(content.turns.map(\.id)).count == content.turns.count,
              title.count <= 120, updated.timeIntervalSince1970.isFinite,
              (content.instructions?.utf8.count ?? 0) <= 32_000 else { throw SyncError.invalidData }
    }
    func localContent(preserving previous: AIChatRecord?) throws -> AIChatRecord.Content {
        let incoming = Dictionary(uniqueKeysWithValues: content.turns.map { ($0.id, $0) })
        // Old clients cannot silently remove or rebind an attachment they do not understand.
        for local in previous?.content.turns ?? [] where !(local.attachments ?? []).isEmpty {
            guard let replacement = incoming[local.id], replacement.question == local.question else { throw SyncError.deferred }
        }
        let originals = Dictionary(uniqueKeysWithValues: (previous?.content.turns ?? []).map { ($0.id, $0) })
        let turns = content.turns.map { value -> AIConversationTurn in
            let local = originals[value.id]
            var turn = AIConversationTurn(question: value.question, attachments: local?.attachments)
            turn.id = value.id; turn.answer = value.answer; turn.complete = value.complete
            if local?.question == value.question, local?.answer == value.answer, local?.complete == value.complete {
                turn.progress = local?.progress
            }
            return turn
        }
        let model: AIChatRecord.ModelReference
        if let previous { model = previous.content.model }
        else { model = .init(syncedModel: content.model.model) }
        return .init(model: model, turns: turns, instructions: content.instructions)
    }
}

/// Local directory paths and security-scoped bookmarks are intentionally absent.
struct SyncedChatProject: Codable {
    var syncVersion = 2
    let id: UUID
    let name: String
    let symbol: String
    let instructions: String
    init(_ project: AIChatProject) {
        id = project.id; name = project.name; symbol = project.symbol; instructions = project.instructions
    }
    func validate(id expected: UUID) throws {
        guard syncVersion == 2 else { throw SyncError.newerVersion }
        guard id == expected, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name.count <= 120, symbol.utf8.count <= 256, instructions.utf8.count <= 32_000 else { throw SyncError.invalidData }
    }
}

/// Runtime reservations are shared by every repository/session using this local DB.
/// No lock is held while waiting for a queue, UI callback, or cloud I/O.
final class ConversationSyncLease: @unchecked Sendable {
    private let release: @Sendable () -> Void
    init(_ release: @escaping @Sendable () -> Void) { self.release = release }
    deinit { release() }
}
enum ConversationSyncActivity {
    private static let lock = NSLock()
    private static var reservations: [String: [String: Int]] = [:]
    private static func key(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
    static func reserve(_ url: URL, keys: [String], notify: Bool) -> ConversationSyncLease {
        let path = key(url), gate = SyncMutationLock.database(url)
        gate.lock(); lock.lock()
        for id in keys { reservations[path, default: [:]][id, default: 0] += 1 }
        lock.unlock(); gate.unlock()
        return ConversationSyncLease {
            gate.lock(); lock.lock()
            for id in keys {
                let count = (reservations[path]?[id] ?? 1) - 1
                if count == 0 { reservations[path]?[id] = nil } else { reservations[path]?[id] = count }
            }
            if reservations[path]?.isEmpty == true { reservations[path] = nil }
            lock.unlock(); gate.unlock()
            if notify { NotificationCenter.default.post(name: .keylaneSyncSourceChanged, object: nil) }
        }
    }
    static func blocks(_ url: URL, id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let values = reservations[key(url)] ?? [:]
        return values["*"] != nil || values[id] != nil
    }
}

extension Notification.Name {
    static let keylaneConversationSyncApplied = Notification.Name("org.keylane.ai-conversation.sync-applied")
}

extension AIConversationRepository: SyncParticipant {
    var category: SyncCategory { .chats }
    private static let projectPrefix = "project:"
    func snapshot() throws -> SyncLocalSnapshot {
        let gate = syncMutationGate; gate.lock(); defer { gate.unlock() }
        let ids = try list().map { $0.id.uuidString } + projects().map { Self.projectPrefix + $0.id.uuidString }
        var payloads: [String: SyncPayload] = [:]
        for id in ids {
            guard let stamp = try fingerprint(id: id) else { continue }
            payloads[id] = .init(fingerprint: stamp) { [self] in
                let gate = syncMutationGate; gate.lock(); defer { gate.unlock() }
                guard try fingerprint(id: id) == stamp, let value = try current(id: id) else { throw SyncError.cancelled }
                return value
            }
        }
        return .init(payloads: payloads)
    }
    func current(id: String) throws -> Data? {
        let gate = syncMutationGate; gate.lock(); defer { gate.unlock() }
        if id.hasPrefix(Self.projectPrefix) {
            guard let uuid = UUID(uuidString: String(id.dropFirst(Self.projectPrefix.count))) else { throw SyncError.invalidData }
            return try projects().first { $0.id == uuid }.map { try SyncHash.encode(SyncedChatProject($0)) }
        }
        guard let uuid = UUID(uuidString: id) else { throw SyncError.invalidData }
        guard let record = try load(uuid), let summary = try summary(uuid) else { return nil }
        let projectID = try projects().contains { $0.id == summary.projectID } ? summary.projectID : nil
        return try SyncHash.encode(SyncedConversation(record: record, summary: summary, projectID: projectID))
    }
    func fingerprint(id: String) throws -> String? { try syncLocalFingerprint(id: id) }
    func applyIfUnchanged(id: String, data: Data?, fingerprint expected: String?) throws -> String? {
        let gate = syncMutationGate; gate.lock(); defer { gate.unlock() }
        guard !ConversationSyncActivity.blocks(syncURL, id: id) else { throw SyncError.deferred }
        guard try fingerprint(id: id) == expected else { throw SyncError.cancelled }
        try apply(id: id, data: data)
        return try fingerprint(id: id)
    }
    func apply(id: String, data: Data?) throws {
        let gate = syncMutationGate; gate.lock(); defer { gate.unlock() }
        guard !ConversationSyncActivity.blocks(syncURL, id: id) else { throw SyncError.deferred }
        guard data.map({ $0.count <= 96 * 1024 * 1024 }) ?? true else { throw SyncError.limit }
        if id.hasPrefix(Self.projectPrefix) {
            guard let uuid = UUID(uuidString: String(id.dropFirst(Self.projectPrefix.count))) else { throw SyncError.invalidData }
            let value = try data.map { try JSONDecoder().decode(SyncedChatProject.self, from: $0) }
            try value?.validate(id: uuid)
            try applySyncProject(uuid, value: value)
        } else {
            guard let uuid = UUID(uuidString: id) else { throw SyncError.invalidData }
            let value = try data.map { try JSONDecoder().decode(SyncedConversation.self, from: $0) }
            try value?.validate(id: uuid)
            try applySyncConversation(uuid, value: value)
        }
    }
}


import Foundation

/// A local conversation preset, not a task, scheduler or grant of access.
struct AIAgentProfile: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name = ""
    var instructions = ""
    var defaultModel: AIChatRecord.ModelReference?
    var toolNames: Set<String> = []

    func validated() throws -> Self {
        var profile = self
        profile.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.instructions = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...100).contains(profile.name.count), profile.instructions.utf8.count <= 16_000,
              toolNames.count <= 128, toolNames.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 128 })
        else { throw AIAgentLibrary.Failure.invalid }
        return profile
    }
}

final class AIAgentLibrary {
    enum Failure: LocalizedError {
        case invalid, unreadable
        var errorDescription: String? {
            switch self {
            case .invalid: "请输入角色名称。最多保存 64 个角色，每个角色的指令最多 16 KB。"
            case .unreadable: "无法读取已保存的角色配置。原始数据未被覆盖。"
            }
        }
    }

    private static let key = "aiAgentProfiles.v1"
    private static let maximumBytes = 2_000_000
    private let preferences: UserDefaults
    let loadError: Failure?
    private(set) var profiles: [AIAgentProfile] = []

    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        guard let stored = preferences.object(forKey: Self.key) else { loadError = nil; return }
        guard let data = stored as? Data, data.count <= Self.maximumBytes,
              let decoded = try? JSONDecoder().decode([AIAgentProfile].self, from: data),
              decoded.count <= 64, Set(decoded.map(\.id)).count == decoded.count,
              let validated = try? decoded.map({ try $0.validated() }) else { loadError = .unreadable; return }
        profiles = validated
        loadError = nil
    }

    func save(_ draft: AIAgentProfile) throws {
        let profile = try draft.validated()
        var updated = profiles
        if let index = updated.firstIndex(where: { $0.id == profile.id }) { updated[index] = profile }
        else { updated.append(profile) }
        try persist(updated)
    }

    func remove(_ id: UUID) throws {
        try persist(profiles.filter { $0.id != id })
    }

    private func persist(_ updated: [AIAgentProfile]) throws {
        if let loadError { throw loadError }
        guard updated != profiles else { return }
        let bytes = try JSONEncoder().encode(updated)
        guard updated.count <= 64, bytes.count <= Self.maximumBytes else { throw Failure.invalid }
        preferences.set(bytes, forKey: Self.key)
        profiles = updated
    }
}

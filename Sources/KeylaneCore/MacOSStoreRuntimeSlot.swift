import Foundation

/// The profile has one execution slot across Launcher commands and AI Tools.
actor MacOSStoreRuntimeSlot {
    private struct Active {
        let installation: UUID
        let generation: UInt64
        let authorization: UUID?
        let cancel: @Sendable () -> Void
        let wait: @Sendable () async -> Void
    }
    private var active: Active?
    private var retired = false

    /// This slot belongs to one backend lifetime. Never reopen a retired slot:
    /// a delayed invocation may still carry a valid installation generation.
    func retireAndWait() async {
        retired = true
        guard let slot = active else { return }
        slot.cancel()
        await slot.wait()
    }

    func run<T: Sendable>(installation: UUID, generation: UInt64, authorization: UUID? = nil,
                          perform: @escaping @Sendable () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        guard !retired else { throw MacOSExtensionRunAdmission.Failure.retired }
        guard active == nil else { throw MacOSExtensionRunAdmission.Failure.busy }
        let task = Task {
            try Task.checkCancellation()
            return try await perform()
        }
        active = .init(installation: installation, generation: generation, authorization: authorization,
                       cancel: { task.cancel() }, wait: { _ = await task.result })
        defer { active = nil }
        let value = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        guard !retired else { throw MacOSExtensionRunAdmission.Failure.retired }
        return value
    }

    /// Ordinary commands already have a synchronous ticket quarantine and use
    /// their existing admission. A revoked Tool holds the slot until reaped.
    func revokeTool(installation: UUID, before generation: UInt64? = nil, authorization: UUID? = nil) async {
        guard let slot = active, slot.installation == installation, let current = slot.authorization,
              generation.map({ slot.generation < $0 }) ?? (current == authorization) else { return }
        slot.cancel()
        await slot.wait()
    }
}

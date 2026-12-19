#if KEYLANE_LOCAL_STORE_TEST
import Foundation
import os

/// A memory-only trial. No store identity, persisted grants or background scheduling.
package final class RaycastPrebuiltSession: Sendable {
    package let commands: [RaycastExtensionManifest.Command]
    let id = UUID()
    private let owner: UUID
    private let source: URL
    private let digest: String
    private let outputs: [MacOSExtensionBuild.File]
    private let revoked = OSAllocatedUnfairLock(initialState: false)

    private init(owner: UUID, source: URL, commands: [RaycastExtensionManifest.Command],
                 artifact: MacOSExtensionBuild.Artifact) {
        self.owner = owner
        self.source = source
        self.commands = commands
        digest = artifact.inventory.projectDigest
        outputs = artifact.commands
    }

    static func build(_ source: URL, owner: UUID, using builder: MacOSExtensionBuild.Coordinator,
                      verify: @escaping @Sendable () throws -> Void) async throws -> RaycastPrebuiltSession {
        try Task.checkCancellation()
        try verify()
        let launch = try RaycastPrebuiltLaunch.prepare(source)
        let artifact = try await builder.build(launch.plan) {
            try verify()
            try launch.checkCurrent()
            return true
        }
        try Task.checkCancellation()
        return RaycastPrebuiltSession(owner: owner, source: source, commands: launch.commands, artifact: artifact)
    }

    package var isRevoked: Bool { revoked.withLock { $0 } }
    package func revoke() { revoked.withLock { $0 = true } }

    private func checkActive() throws {
        try Task.checkCancellation()
        guard !isRevoked else { throw MacOSExtensionRunAdmission.Failure.retired }
    }

    package func checkCurrent() throws {
        try checkActive()
        do {
            guard try RaycastPrebuiltLaunch.prepare(source).plan.digest == digest else {
                throw MacOSExtensionBuild.Failure.stale
            }
        } catch {
            revoke()
            throw error
        }
        try checkActive()
    }

    func program(for name: String, owner: UUID) throws -> String {
        guard owner == self.owner, let entry = commands.first(where: { $0.name == name })?.entry,
              let file = outputs.first(where: { $0.path == entry }),
              let source = String(data: file.body, encoding: .utf8) else {
            throw MacOSExtensionBuild.Failure.integrity
        }
        try checkCurrent()
        return source
    }
}
#endif

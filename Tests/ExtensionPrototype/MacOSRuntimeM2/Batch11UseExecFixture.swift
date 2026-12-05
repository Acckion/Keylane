import Foundation
import os
@testable import KeylaneCore

enum Batch11UseExecFixture {
    struct UnexpectedView: Error, CustomStringConvertible {
        let description: String
    }

    @MainActor static func run(driver: MacOSRestrictedNoViewDriver, scratch: URL) async throws {
        let bytes = try Data(contentsOf: scratch.appendingPathComponent("Batch11UseExec.js"))
        let installation = StoreRuntimeBridge.Installation(id: UUID().uuidString, generation: 1)
        let receipt = StoreRuntimeBridge.Receipt(provenance: .init(installation: installation, entry: "src/fixture.tsx",
            projectDigest: "", runtimeDigest: ""), artifactDigest: MacOSExtensionBuild.hash(bytes))
        let lease = OSAllocatedUnfairLock(initialState: true)
        var launch = StoreGuestLaunchContext()
        launch.mode = .view
        let ticket = StoreGuestRunTicket(id: UUID(), profileID: UUID(), installation: installation, receipt: receipt,
            commandID: "extension:raycast:fixture/use-exec/view", capabilities: [MacOSReviewedViewSession.capability],
            launchContext: launch, macOSLease: lease, liveLease: { lease.withLock { $0 } })
        let mailbox = MacOSReviewedViewSession.Mailbox()
        var latest: (MacOSReviewedViewSession.Detail, Int)?
        let presentation = MacOSReviewedViewSession.Presentation(mailbox: mailbox) { latest = ($0, $1) }
        let task = Task { try await driver.runView(bytes: bytes, ticket: ticket, presentation: presentation) }
        defer { task.cancel() }

        func wait(_ state: String, after revision: Int = -1) async throws {
            for _ in 0..<200 {
                if let (detail, current) = latest, current > revision, detail.markdown == state { return }
                try await Task.sleep(for: .milliseconds(5))
            }
            throw UnexpectedView(description: "Expected '\(state)', got '\(latest?.0.markdown ?? "no frame")'")
        }
        try await wait("0|0|0|first|idle")
        let scenarios = [
            ("Run", "1|0|0|first|loading"), ("Success", "1|0|1|first|parsed:first"),
            ("Run", "2|0|1|first|loading"), ("Failure", "2|0|1|first|Fixture failed"),
            ("Run", "3|0|1|first|loading"), ("Timeout", "3|0|1|first|Fixture timed out"),
            ("Run", "4|0|1|first|loading"), ("Change", "4|1|1|second|idle"), ("Success", "4|1|1|second|idle"),
            ("Run", "5|1|1|second|loading"), ("Unmount", "5|2|1|unmounted"), ("Success", "5|2|1|unmounted"),
            ("Remount", "5|2|1|second|idle"),
            ("Run", "6|2|1|second|loading"), ("Revoke", "6|3|1|second|Fixture unavailable"),
            ("Restore", "6|3|1|second|idle"), ("Success", "6|3|1|second|idle"),
            ("Run", "7|3|1|second|loading"), ("Success", "7|3|2|second|parsed:second")
        ]
        for (title, state) in scenarios {
            guard let (detail, revision) = latest, let action = detail.actions.first(where: { $0.title == title }) else {
                throw UnexpectedView(description: "Missing action '\(title)'")
            }
            mailbox.submit(.action(.action(action.id)), revision: revision)
            try await wait(state, after: revision)
        }
        guard let latest else { throw UnexpectedView(description: "Missing final frame") }
        mailbox.submit(.finish, revision: latest.1)
        try await task.value
    }
}

import Foundation
import XCTest
import SQLite3
import os
@testable import KeylaneCore

@MainActor private final class HandoffVisibility {
    var visible = true
}

@MainActor final class MacOSReviewedSQLiteSourceHandoffTests: XCTestCase {
    private let declaredName = "//Library/Application Support/Zed/db/0-stable/db.sqlite"
    private func fixture() throws -> (URL, URL, Data) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        let file = dir.appendingPathComponent("synthetic.sqlite")
        var db: OpaquePointer?
        guard sqlite3_open(file.path, &db) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        let status = sqlite3_exec(db, "CREATE TABLE migrations(domain TEXT, step INTEGER); INSERT INTO migrations VALUES('WorkspaceDb',34)", nil, nil, nil)
        sqlite3_close(db)
        guard status == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        return (dir, file, try Data(contentsOf: file))
    }
    private func command(_ virtualName: String, id: Int = 1) throws -> MacOSReviewedDataBroker.Command {
        let object: [String: Any] = ["kind":"sqlite", "id":id, "url":virtualName,
                                     "statement":"SELECT MAX(step) FROM migrations WHERE domain = 'WorkspaceDb'"]
        return try JSONDecoder().decode(MacOSReviewedDataBroker.Command.self, from: JSONSerialization.data(withJSONObject: object))
    }
    private func next(_ broker: MacOSReviewedDataBroker) async throws -> MacOSReviewedDataBroker.Reply {
        for _ in 0..<10_000 { if let value = broker.take() { return value }; await Task.yield() }
        XCTFail("Synthetic broker timed out"); throw CancellationError()
    }
    func testExplicitSelectionTicketAndBrokerHandoff() async throws {
        let (dir, file, expected) = try fixture(); defer { try? FileManager.default.removeItem(at: dir) }
        let visibility = HandoffVisibility(), installationID = UUID(), invocationID = UUID()
        let handoff = try XCTUnwrap(MacOSReviewedSQLiteSourceHandoff(installationID: installationID,
            commandID: "extension:fixture/zed", generation: 8, virtualName: declaredName, isVisible: { visibility.visible }))
        XCTAssertTrue(handoff.select(file: file))
        let installation = StoreRuntimeBridge.Installation(id: installationID.uuidString, generation: 8)
        let provenance = StoreRuntimeBridge.Provenance(installation: installation, entry: "src/main.js",
            projectDigest: String(repeating: "a", count: 64), runtimeDigest: String(repeating: "b", count: 64))
        let receipt = StoreRuntimeBridge.Receipt(provenance: provenance, artifactDigest: String(repeating: "c", count: 64))
        let lock = OSAllocatedUnfairLock(initialState: true)
        let ticket = StoreGuestRunTicket(id: invocationID, profileID: UUID(), installation: installation, receipt: receipt,
            commandID: "extension:fixture/zed", capabilities: [MacOSReviewedViewSession.capability, MacOSReviewedViewSession.selectedSQLite],
            launchContext: .init(), macOSLease: lock, liveLease: { lock.withLock { $0 } })
        XCTAssertTrue(ticket.consumeForStart())
        let scope = MacOSReviewedSQLiteReferenceController.Scope(installationID: installationID, commandID: ticket.commandID,
            invocationID: ticket.id, generation: installation.generation)
        let presentation = MacOSReviewedViewSession.Presentation(mailbox: .init(), isActive: { visibility.visible },
            sqliteVirtualReference: handoff.controller, bindSQLiteVirtualScope: { handoff.bind(scope: $0) }, publish: { _, _ in })
        let broker = MacOSReviewedDataBroker(transport: nil, allowVirtualSQLiteNames: true, authorized: { true })
        let request = try command(declaredName)
        let routes = try MacOSReviewedSQLiteBrokerRoute.prepareFrame(controller: handoff.controller, scope: scope,
            requests: [request], revision: 0, bindScope: presentation.bindSQLiteVirtualScope,
            isVisible: { presentation.isVisible() }, isAuthorized: { ticket.allowsEffect(MacOSReviewedViewSession.selectedSQLite) })
        XCTAssertTrue(handoff.controller.isKnown(scope: scope, virtualName: declaredName))
        XCTAssertFalse(handoff.controller.isKnown(scope: scope, virtualName: String(declaredName.dropFirst())))
        try ticket.commitMacOSEffects([MacOSReviewedViewSession.capability, MacOSReviewedViewSession.selectedSQLite]) {
            try broker.accept([request], sqlite: { routes[$0.id] })
        }
        let reply = try await next(broker)
        XCTAssertEqual(reply.checkedForDelivery().sqlite?.database, expected)
        handoff.retire()
        XCTAssertNil(reply.checkedForDelivery().sqlite)
        XCTAssertFalse(handoff.bind(scope: scope)); XCTAssertFalse(handoff.select(file: file))
        broker.stop()
    }
    func testInvalidSelectionPreservesOldAndReplacementRevokes() async throws {
        let (dir, first, firstBytes) = try fixture(); defer { try? FileManager.default.removeItem(at: dir) }
        let (otherDir, second, secondBytes) = try fixture(); defer { try? FileManager.default.removeItem(at: otherDir) }
        let installationID = UUID(), commandID = "extension:fixture/zed"
        let handoff = try XCTUnwrap(MacOSReviewedSQLiteSourceHandoff(installationID: installationID,
            commandID: commandID, generation: 3, virtualName: declaredName, isVisible: { true }))
        XCTAssertTrue(handoff.select(file: first))
        let scope = MacOSReviewedSQLiteReferenceController.Scope(installationID: installationID, commandID: commandID,
            invocationID: UUID(), generation: 3)
        XCTAssertTrue(handoff.bind(scope: scope))
        let lease = try XCTUnwrap(handoff.controller.prepare(scope: scope, virtualName: declaredName))
        XCTAssertFalse(handoff.select(file: dir))
        XCTAssertFalse(handoff.select(file: dir.appendingPathComponent("missing")))
        let firstResult = await handoff.controller.read(lease); XCTAssertEqual(firstResult, firstBytes)
        XCTAssertTrue(handoff.select(file: second))
        let revoked = await handoff.controller.read(lease); XCTAssertNil(revoked)
        XCTAssertTrue(handoff.bind(scope: scope))
        let newLease = try XCTUnwrap(handoff.controller.prepare(scope: scope, virtualName: declaredName))
        let secondResult = await handoff.controller.read(newLease); XCTAssertEqual(secondResult, secondBytes)
        let wrongGeneration = MacOSReviewedSQLiteReferenceController.Scope(installationID: installationID, commandID: commandID,
            invocationID: UUID(), generation: 4)
        XCTAssertFalse(handoff.bind(scope: wrongGeneration))
    }
    func testVisibleLifetimeAndRejectedIdentity() throws {
        let (dir, file, _) = try fixture(); defer { try? FileManager.default.removeItem(at: dir) }
        let visibility = HandoffVisibility(), id = UUID()
        XCTAssertNil(MacOSReviewedSQLiteSourceHandoff(installationID: id, commandID: "", generation: 0, virtualName: declaredName, isVisible: { true }))
        let handoff = try XCTUnwrap(MacOSReviewedSQLiteSourceHandoff(installationID: id,
            commandID: "extension:fixture/zed", generation: 2, virtualName: declaredName, isVisible: { visibility.visible }))
        XCTAssertTrue(handoff.select(file: file))
        let wrong = MacOSReviewedSQLiteReferenceController.Scope(installationID: UUID(), commandID: "extension:fixture/zed", invocationID: UUID(), generation: 2)
        XCTAssertFalse(handoff.bind(scope: wrong))
        let scope = MacOSReviewedSQLiteReferenceController.Scope(installationID: id, commandID: "extension:fixture/zed", invocationID: UUID(), generation: 2)
        XCTAssertTrue(handoff.bind(scope: scope)); visibility.visible = false
        XCTAssertFalse(handoff.controller.isKnown(scope: scope, virtualName: declaredName))
        XCTAssertFalse(handoff.bind(scope: scope))
        visibility.visible = true
        XCTAssertFalse(handoff.bind(scope: scope))
        XCTAssertFalse(handoff.select(file: file))
    }
}

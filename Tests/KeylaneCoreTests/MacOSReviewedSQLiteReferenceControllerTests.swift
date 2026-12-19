import Foundation
import XCTest
import os
@testable import KeylaneCore

private actor SQLiteGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var arrived = false
    func wait() async {
        arrived = true
        await withCheckedContinuation { continuation = $0 }
    }
    func isWaiting() -> Bool { arrived }
    func release() { continuation?.resume(); continuation = nil }
}
private final class ReadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func add() { lock.withLock { value += 1 } }
    func get() -> Int { lock.withLock { value } }
}
@MainActor private final class SQLiteCancellationBox {
    var task: Task<Data?, Never>?
    var checks = 0
}
@MainActor private final class SQLiteSelectionBox {
    var selection = MacOSReviewedFileSelection()
    var active = true
}

@MainActor final class MacOSReviewedSQLiteReferenceControllerTests: XCTestCase {
    typealias Controller = MacOSReviewedSQLiteReferenceController
    let virtualName = "//Library/Application Support/Zed/db/0-stable/db.sqlite"

    private func makeFixture() throws -> (URL, Data, SQLiteSelectionBox, String) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let file = folder.appendingPathComponent("synthetic.sqlite")
        var data = Data(repeating: 0, count: 1024)
        data.replaceSubrange(0..<16, with: Data("SQLite format 3\0".utf8))
        data[18] = 1; data[19] = 1
        try data.write(to: file)
        let box = SQLiteSelectionBox()
        let token = try XCTUnwrap(box.selection.replace(field: "db", picks: [file])?.first?.token)
        return (folder, data, box, token)
    }
    func scope(command: String = "extension:fixture/db", generation: UInt64 = 7) -> Controller.Scope {
        .init(installationID: UUID(), commandID: command, invocationID: UUID(), generation: generation)
    }
    private func waitForGate(_ gate: SQLiteGate) async throws {
        for _ in 0..<10_000 {
            if await gate.isWaiting() { return }
            await Task.yield()
        }
        XCTFail("Timed out waiting for synthetic task gate")
        throw CancellationError()
    }
    func testExactBindingAndNoMetadataIO() async throws {
        let (folder, data, box, token) = try makeFixture(); defer { try? FileManager.default.removeItem(at: folder) }
        let counter = ReadCounter(), controller = Controller(beforeRead: {}, willRead: { counter.add() })
        let identity = scope()
        XCTAssertTrue(controller.bind(scope: identity, virtualName: virtualName, selection: box.selection, token: token,
                                      isCurrent: { box.active && box.selection.containsCurrentToken(token) }))
        XCTAssertTrue(controller.isKnown(scope: identity, virtualName: virtualName))
        XCTAssertEqual(controller.activeAlias(scope: identity), virtualName)
        XCTAssertFalse(controller.isKnown(scope: identity, virtualName: String(virtualName.dropFirst())))
        XCTAssertEqual(counter.get(), 0)
        let lease = try XCTUnwrap(controller.prepare(scope: identity, virtualName: virtualName))
        let result = await controller.read(lease)
        XCTAssertEqual(result, data); XCTAssertEqual(counter.get(), 1)
        let other = Controller.Scope(installationID: identity.installationID, commandID: identity.commandID,
                                     invocationID: UUID(), generation: identity.generation)
        XCTAssertNil(controller.prepare(scope: other, virtualName: virtualName))
        let wrongGeneration = Controller.Scope(installationID: identity.installationID, commandID: identity.commandID,
                                                invocationID: identity.invocationID, generation: identity.generation + 1)
        XCTAssertNil(controller.prepare(scope: wrongGeneration, virtualName: virtualName))
        box.active = false
        XCTAssertFalse(controller.isKnown(scope: identity, virtualName: virtualName))
        XCTAssertNil(controller.activeAlias(scope: identity))
        let denied = await controller.read(lease); XCTAssertNil(denied)
        controller.revoke()
        XCTAssertNil(controller.prepare(scope: identity, virtualName: virtualName))
    }
    func testUnicodeIdentityAndInvalidDeclarationsFailClosed() throws {
        let (folder, _, box, token) = try makeFixture(); defer { try? FileManager.default.removeItem(at: folder) }
        let controller = Controller(), identity = scope(command: "extension:café")
        let name = "/virtual/café.sqlite"
        XCTAssertTrue(controller.bind(scope: identity, virtualName: name, selection: box.selection, token: token, isCurrent: { true }))
        XCTAssertFalse(controller.isKnown(scope: identity, virtualName: "/virtual/cafe\u{301}.sqlite"))
        let other = Controller.Scope(installationID: identity.installationID, commandID: "extension:cafe\u{301}",
                                     invocationID: identity.invocationID, generation: identity.generation)
        XCTAssertFalse(controller.isKnown(scope: other, virtualName: name))
        XCTAssertNil(controller.activeAlias(scope: other))
        for bad in ["", "/", "///a", "/a//b", "/a/../b", "/assets/a", "/selection/a", "/support/a", "/Users/user/db", "/a\\b", "/a\0b"] {
            XCTAssertFalse(controller.bind(scope: identity, virtualName: bad, selection: box.selection, token: token, isCurrent: { true }), bad)
        }
        let invalid = Controller.Scope(installationID: UUID(), commandID: "", invocationID: UUID(), generation: 0)
        XCTAssertFalse(controller.bind(scope: invalid, virtualName: name, selection: box.selection, token: token, isCurrent: { true }))
        XCTAssertFalse(controller.bind(scope: identity, virtualName: name, selection: box.selection, token: folder.path, isCurrent: { true }))
        XCTAssertTrue(controller.isKnown(scope: identity, virtualName: name))
    }
    func testQueuedReplacementAndPostReadRevocation() async throws {
        let (folder, _, box, token) = try makeFixture(); defer { try? FileManager.default.removeItem(at: folder) }
        let gate = SQLiteGate(), counter = ReadCounter()
        let controller = Controller(beforeRead: { await gate.wait() }, willRead: { counter.add() })
        let identity = scope()
        XCTAssertTrue(controller.bind(scope: identity, virtualName: virtualName, selection: box.selection, token: token,
                                      isCurrent: { box.active && box.selection.containsCurrentToken(token) }))
        let lease = try XCTUnwrap(controller.prepare(scope: identity, virtualName: virtualName))
        let pending = Task { await controller.read(lease) }
        try await waitForGate(gate)
        _ = box.selection.replace(field: "db", picks: [])
        await gate.release()
        let result = await pending.value; XCTAssertNil(result); XCTAssertEqual(counter.get(), 0)

        let file = folder.appendingPathComponent("synthetic.sqlite")
        let next = try XCTUnwrap(box.selection.replace(field: "db", picks: [file])?.first?.token)
        let after = SQLiteGate(), readCounter = ReadCounter()
        let second = Controller(beforeRead: {}, willRead: { readCounter.add() }, afterRead: { await after.wait() })
        XCTAssertTrue(second.bind(scope: identity, virtualName: virtualName, selection: box.selection, token: next,
                                  isCurrent: { box.active && box.selection.containsCurrentToken(next) }))
        let secondLease = try XCTUnwrap(second.prepare(scope: identity, virtualName: virtualName))
        let inFlight = Task { await second.read(secondLease) }
        try await waitForGate(after)
        XCTAssertEqual(readCounter.get(), 1)
        second.revoke(); await after.release()
        let revoked = await inFlight.value; XCTAssertNil(revoked)
    }
    func testBrokerRejectsCancellationDuringFinalMainActorCheck() async {
        let box = SQLiteCancellationBox(), counter = ReadCounter()
        let task = Task.detached {
            await MacOSReviewedFileSelection.readSQLiteIfCurrent(isCurrent: {
                box.checks += 1
                if box.checks == 2 { box.task?.cancel() }
                return true
            }, isAuthorized: { true }, read: { counter.add(); return Data([1]) })
        }
        box.task = task
        let result = await task.value
        XCTAssertNil(result); XCTAssertEqual(counter.get(), 1); XCTAssertEqual(box.checks, 2)
    }

    private func sqliteCommand(_ name: String, id: Int) throws -> MacOSReviewedDataBroker.Command {
        let value: [String: Any] = ["kind": "sqlite", "id": id, "url": name, "statement": "SELECT 1"]
        return try JSONDecoder().decode(MacOSReviewedDataBroker.Command.self, from: JSONSerialization.data(withJSONObject: value))
    }
    private func waitForReply(_ broker: MacOSReviewedDataBroker) async throws -> MacOSReviewedDataBroker.Reply {
        for _ in 0..<10_000 {
            if let reply = broker.take() { return reply }
            await Task.yield()
        }
        XCTFail("Timed out waiting for synthetic SQLite broker")
        throw CancellationError()
    }
    func testBrokerOptInRouteAndRetirementBeforeDelivery() async throws {
        let (folder, data, box, token) = try makeFixture(); defer { try? FileManager.default.removeItem(at: folder) }
        let identity = scope(), controller = Controller()
        XCTAssertTrue(controller.bind(scope: identity, virtualName: virtualName, selection: box.selection, token: token,
                                      isCurrent: { box.active && box.selection.containsCurrentToken(token) }))
        let command = try sqliteCommand(virtualName, id: 1)
        let defaultBroker = MacOSReviewedDataBroker(transport: nil, authorized: { true })
        XCTAssertThrowsError(try defaultBroker.validate([command]))
        XCTAssertNoThrow(try defaultBroker.validate([try sqliteCommand(token, id: 1)]))
        let broker = MacOSReviewedDataBroker(transport: nil, allowVirtualSQLiteNames: true, authorized: { true })
        let route = try XCTUnwrap(MacOSReviewedSQLiteBrokerRoute.prepare(controller: controller, scope: identity,
            name: virtualName, statement: "SELECT 1", requestID: 1, isVisible: { true }, isAuthorized: { true }))
        try broker.accept([command], sqlite: { _ in route })
        let completed = try await waitForReply(broker)
        XCTAssertEqual(completed.sqlite?.database, data)
        controller.revoke()
        let delivered = completed.checkedForDelivery()
        XCTAssertNil(delivered.sqlite); XCTAssertEqual(delivered.error, "unavailable")
        broker.stop()
    }
    func testBrokerRejectsUnknownAndCancelsQueuedWork() async throws {
        let (folder, _, box, token) = try makeFixture(); defer { try? FileManager.default.removeItem(at: folder) }
        let identity = scope(), gate = SQLiteGate(), counter = ReadCounter()
        let controller = Controller(beforeRead: { await gate.wait() }, willRead: { counter.add() })
        XCTAssertTrue(controller.bind(scope: identity, virtualName: virtualName, selection: box.selection, token: token,
                                      isCurrent: { box.active && box.selection.containsCurrentToken(token) }))
        XCTAssertNil(MacOSReviewedSQLiteBrokerRoute.prepare(controller: controller, scope: identity,
            name: "/unknown/db.sqlite", statement: "SELECT 1", requestID: 1, isVisible: { true }, isAuthorized: { true }))
        let wrongScope = Controller.Scope(installationID: identity.installationID, commandID: identity.commandID,
                                         invocationID: UUID(), generation: identity.generation)
        XCTAssertNil(MacOSReviewedSQLiteBrokerRoute.prepare(controller: controller, scope: wrongScope,
            name: virtualName, statement: "SELECT 1", requestID: 1, isVisible: { true }, isAuthorized: { true }))
        XCTAssertNil(MacOSReviewedSQLiteBrokerRoute.prepare(controller: controller, scope: identity,
            name: virtualName, statement: "SELECT 1", requestID: 1, isVisible: { false }, isAuthorized: { true }))
        XCTAssertNil(MacOSReviewedSQLiteBrokerRoute.prepare(controller: controller, scope: identity,
            name: virtualName, statement: "SELECT 1", requestID: 1, isVisible: { true }, isAuthorized: { false }))
        let broker = MacOSReviewedDataBroker(transport: nil, allowVirtualSQLiteNames: true, authorized: { true })
        let unknown = try sqliteCommand("/unknown/db.sqlite", id: 1)
        try broker.accept([unknown], sqlite: { _ in nil })
        let denied = try await waitForReply(broker)
        XCTAssertNil(denied.sqlite); XCTAssertEqual(denied.error, "denied")
        let command = try sqliteCommand(virtualName, id: 2)
        let route = try XCTUnwrap(MacOSReviewedSQLiteBrokerRoute.prepare(controller: controller, scope: identity,
            name: virtualName, statement: "SELECT 1", requestID: 2, isVisible: { true }, isAuthorized: { true }))
        try broker.accept([command], sqlite: { _ in route })
        try await waitForGate(gate)
        broker.stop(); controller.revoke(); await gate.release()
        for _ in 0..<100 { await Task.yield() }
        XCTAssertNil(broker.take()); XCTAssertEqual(counter.get(), 0)
    }

    func testRealTicketHandoffPreparesOutsideCommitLock() async throws {
        let (folder, data, box, token) = try makeFixture(); defer { try? FileManager.default.removeItem(at: folder) }
        let installation = StoreRuntimeBridge.Installation(id: UUID().uuidString, generation: 4)
        let provenance = StoreRuntimeBridge.Provenance(installation: installation, entry: "src/main.js", projectDigest: String(repeating: "a", count: 64), runtimeDigest: String(repeating: "b", count: 64))
        let receipt = StoreRuntimeBridge.Receipt(provenance: provenance, artifactDigest: String(repeating: "c", count: 64))
        let lock = OSAllocatedUnfairLock(initialState: true)
        let ticket = StoreGuestRunTicket(id: UUID(), profileID: UUID(), installation: installation, receipt: receipt,
            commandID: "extension:fixture/db", capabilities: [MacOSReviewedViewSession.capability, MacOSReviewedViewSession.selectedSQLite],
            launchContext: .init(), macOSLease: lock, liveLease: { lock.withLock { $0 } })
        XCTAssertTrue(ticket.consumeForStart())
        let identity = Controller.Scope(installationID: try XCTUnwrap(UUID(uuidString: installation.id)),
            commandID: ticket.commandID, invocationID: ticket.id, generation: installation.generation)
        let controller = Controller(), command = try sqliteCommand(virtualName, id: 1)
        let broker = MacOSReviewedDataBroker(transport: nil, allowVirtualSQLiteNames: true, authorized: { true })
        try broker.validate([command])
        let routes = try MacOSReviewedSQLiteBrokerRoute.prepareFrame(controller: controller, scope: identity,
            requests: [command], revision: 0, bindScope: { scope in
                guard ticket.allowsEffect(MacOSReviewedViewSession.selectedSQLite) else { return false }
                return controller.bind(scope: scope, virtualName: self.virtualName, selection: box.selection, token: token,
                    isCurrent: { box.active && box.selection.containsCurrentToken(token) && ticket.isCurrent() })
            }, isVisible: { true }, isAuthorized: { ticket.allowsEffect(MacOSReviewedViewSession.selectedSQLite) })
        try ticket.commitMacOSEffects([MacOSReviewedViewSession.capability, MacOSReviewedViewSession.selectedSQLite]) {
            try broker.accept([command], sqlite: { request in routes[request.id] })
        }
        let completed = try await waitForReply(broker)
        XCTAssertEqual(completed.checkedForDelivery().sqlite?.database, data)
        controller.revoke(scope: identity)
        XCTAssertNil(completed.checkedForDelivery().sqlite)
        broker.stop()
    }

    func testExistingBrokerPreflightAvoidsReadForStaleSelection() async {
        let counter = ReadCounter()
        let result = await MacOSReviewedFileSelection.readSQLiteIfCurrent(isCurrent: { false }, isAuthorized: { true }, read: { counter.add(); return Data([1]) })
        XCTAssertNil(result); XCTAssertEqual(counter.get(), 0)
        let allowed = await MacOSReviewedFileSelection.readSQLiteIfCurrent(isCurrent: { true }, isAuthorized: { true }, read: { counter.add(); return Data([1]) })
        XCTAssertEqual(allowed, Data([1])); XCTAssertEqual(counter.get(), 1)
    }
}

import Foundation
import XCTest
import SQLite3
import os
@testable import KeylaneCore

@MainActor private final class ZedBrokerObservation {
    var names: [String] = []
    var statements: [String] = []
    var sawAlpha = false
    var error: Error?
}

@MainActor final class MacOSReviewedZedBrokerFixtureTests: XCTestCase {
    func testOriginalZedUsesExactVirtualNameThroughActualBroker() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let bundlePath = env["KEYLANE_ZED_BROKER_BUNDLE"], let helperPath = env["KEYLANE_ZED_BROKER_HELPER"] else {
            throw XCTSkip("Provide the isolated original Zed bundle and unsigned runtime helper")
        }
        let source = try String(contentsOfFile: bundlePath, encoding: .utf8)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("synthetic.sqlite")
        var db: OpaquePointer?
        guard sqlite3_open(file.path, &db) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        let sql = """
        PRAGMA journal_mode=DELETE;
        CREATE TABLE migrations(domain TEXT,step INTEGER);
        INSERT INTO migrations VALUES('WorkspaceDb',34);
        CREATE TABLE workspaces(workspace_id INTEGER,paths TEXT,paths_order TEXT,timestamp TEXT,window_id INTEGER,session_id TEXT,remote_connection_id INTEGER);
        CREATE TABLE remote_connections(id INTEGER,host TEXT,user TEXT,port INTEGER,kind TEXT,distro TEXT,name TEXT);
        INSERT INTO workspaces VALUES(7,'/synthetic/alpha','0','2026-01-01',NULL,NULL,NULL);
        """
        let status = sqlite3_exec(db, sql, nil, nil, nil); sqlite3_close(db)
        guard status == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        let name = "//Library/Application Support/Zed/db/0-stable/db.sqlite"
        let installation = StoreRuntimeBridge.Installation(id: UUID().uuidString, generation: 9)
        let provenance = StoreRuntimeBridge.Provenance(installation: installation, entry: "src/search.tsx",
            projectDigest: String(repeating: "a", count: 64), runtimeDigest: String(repeating: "b", count: 64))
        let receipt = StoreRuntimeBridge.Receipt(provenance: provenance, artifactDigest: MacOSExtensionBuild.hash(Data(source.utf8)))
        let live = OSAllocatedUnfairLock(initialState: true)
        let capabilities: Set<String> = ["view.render", "preferences.read", "desktop.applications.read", "data.sqlite.selection.read", "cache.write", "storage.request"]
        let ticket = StoreGuestRunTicket(id: UUID(), profileID: UUID(), installation: installation, receipt: receipt,
            commandID: "extension:fixture/zed", capabilities: capabilities, launchContext: .init(),
            macOSLease: live, liveLease: { live.withLock { $0 } })
        XCTAssertTrue(ticket.consumeForStart())
        let scope = MacOSReviewedSQLiteReferenceController.Scope(installationID: try XCTUnwrap(UUID(uuidString: installation.id)),
            commandID: ticket.commandID, invocationID: ticket.id, generation: installation.generation)
        let handoff = try XCTUnwrap(MacOSReviewedSQLiteSourceHandoff(installationID: scope.installationID,
            commandID: scope.commandID, generation: scope.generation, virtualName: name, isVisible: { true }))
        XCTAssertTrue(handoff.select(file: file))
        let mailbox = MacOSReviewedViewSession.Mailbox(), observation = ZedBrokerObservation()
        let broker = MacOSReviewedDataBroker(transport: nil, allowVirtualSQLiteNames: true, authorized: { false })
        let committed = OSAllocatedUnfairLock(initialState: -1)
        let appBody = try JSONSerialization.data(withJSONObject: [["name":"Zed","bundleId":"dev.zed.Zed","path":"/synthetic/Zed.app"]])
        let runtime = MacOSOwnedHelperProcess()
        let task = Task.detached { () throws -> Void in
            try MacOSReviewedViewSession.run(helper: URL(fileURLWithPath: helperPath), source: source, process: runtime,
                timeout: .seconds(8), capabilities: capabilities,
                storage: .init(cache: "[]", localStorage: "[]"), preferencesJSON: #"{"build":"Zed","showGitBranch":false,"showOpenStatus":false}"#,
                virtualSQLite: true, broker: broker, mailbox: mailbox, isCurrent: { ticket.isCurrent() },
                canAdvance: { index in committed.withLock { $0 == index } }, publish: { detail, revision in
                    Task { @MainActor in
                        do {
                            let requests = detail.dataRequests ?? []
                            print("ZED frame", revision, "requests", requests.map { "\($0.kind):\($0.id):\($0.url ?? "-"):\($0.method ?? "-")" }, "rows", detail.list?.rows.map(\.title) ?? [], "markdown", detail.markdown, "loading", detail.isLoading as Any)
                            try broker.validate(requests)
                            for request in requests where request.kind == .sqlite {
                                observation.names.append(request.url ?? "")
                                observation.statements.append(request.statement ?? "")
                            }
                            let routes = try MacOSReviewedSQLiteBrokerRoute.prepareFrame(controller: handoff.controller, scope: scope,
                                requests: requests, revision: revision, bindScope: { handoff.bind(scope: $0) },
                                isVisible: { true }, isAuthorized: { ticket.allowsEffect(MacOSReviewedViewSession.selectedSQLite) })
                            try ticket.commitMacOSEffects([MacOSReviewedViewSession.capability, MacOSReviewedViewSession.selectedSQLite]) {
                                try broker.accept(requests, sqlite: { request in
                                    guard let route = routes[request.id] else { return nil }
                                    return {
                                        let reply = await route()
                                        print("ZED sqlite reply", reply.id, reply.error ?? "ok", reply.sqlite?.database.count ?? -1)
                                        return reply
                                    }
                                }, desktop: { request in
                                    print("ZED desktop reply", request.id, request.method ?? "-")
                                    guard request.method == "applications" else { return .init(id: request.id, error: "denied") }
                                    return .init(id: request.id, status: 200, headers: [:], body: appBody, url: "desktop")
                                })
                                if detail.list?.rows.contains(where: { $0.title == "alpha" }) == true {
                                    observation.sawAlpha = true
                                    mailbox.submit(.finish, revision: revision)
                                }
                                committed.withLock { $0 = revision }
                            }
                        } catch {
                            print("ZED host error", error)
                            observation.error = error; runtime.cancel(reporting: error)
                        }
                    }
                })
        }
        defer { broker.stop(); handoff.retire() }
        try await task.value
        XCTAssertNil(observation.error)
        XCTAssertTrue(observation.sawAlpha)
        XCTAssertEqual(observation.names.count, 2)
        XCTAssertTrue(observation.names.allSatisfy { $0.utf8.elementsEqual(name.utf8) }, "Unexpected DB name: \(observation.names)")
        XCTAssertEqual(observation.statements.filter { $0.contains("MAX(step)") }.count, 1)
        XCTAssertEqual(observation.statements.filter { $0.contains("FROM workspaces") }.count, 1)
        XCTAssertNil(handoff.controller.prepare(scope: scope, virtualName: String(name.dropFirst())))
        handoff.retire()
        XCTAssertNil(handoff.controller.prepare(scope: scope, virtualName: name))
    }
}

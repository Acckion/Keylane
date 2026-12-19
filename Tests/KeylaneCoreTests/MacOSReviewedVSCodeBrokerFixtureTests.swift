import Foundation
import XCTest
import SQLite3
import os
@testable import KeylaneCore

@MainActor private final class VSCodeBrokerObservation {
    var names: [String] = []
    var statements: [String] = []
    var rows: [String] = []
    var sentDropdown = false
    var completed = false
    var error: Error?
}

@MainActor final class MacOSReviewedVSCodeBrokerFixtureTests: XCTestCase {
    func testOriginalVSCodeThroughTicketHandoffAndBroker() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let bundlePath = env["KEYLANE_VSCODE_BROKER_BUNDLE"], let helperPath = env["KEYLANE_VSCODE_BROKER_HELPER"] else {
            throw XCTSkip("Provide isolated original VS Code bundle and unsigned runtime helper")
        }
        let source = try String(contentsOfFile: bundlePath, encoding: .utf8)
        let cold = env["KEYLANE_VSCODE_BROKER_COLD"] == "1"
        for allow in [true, false] { try await run(source:source, helperPath:helperPath, allow:allow, cold:cold) }
    }

    private func run(source: String, helperPath: String, allow: Bool, cold: Bool) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:dir) }
        let file = dir.appendingPathComponent("synthetic.sqlite")
        var db:OpaquePointer?
        guard sqlite3_open(file.path,&db) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        let schema = """
        PRAGMA journal_mode=DELETE;
        CREATE TABLE ItemTable(key TEXT,value TEXT);
        INSERT INTO ItemTable VALUES('recently.opened','{"entries":[{"folderUri":"file:///synthetic/alpha"}]}');
        """
        let status=sqlite3_exec(db,schema,nil,nil,nil);sqlite3_close(db)
        guard status == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        XCTAssertFalse(FileManager.default.fileExists(atPath:file.path+"-wal"))
        let name="/synthetic/home/Library/Application Support/Visual Studio Code/User/globalStorage/state.vscdb"
        let installation=StoreRuntimeBridge.Installation(id:UUID().uuidString,generation:9)
        let provenance=StoreRuntimeBridge.Provenance(installation:installation,entry:"src/index.tsx",projectDigest:String(repeating:"a",count:64),runtimeDigest:String(repeating:"b",count:64))
        let receipt=StoreRuntimeBridge.Receipt(provenance:provenance,artifactDigest:MacOSExtensionBuild.hash(Data(source.utf8)))
        let live=OSAllocatedUnfairLock(initialState:true)
        let capabilities:Set<String>=["view.render","preferences.read","desktop.applications.read","data.sqlite.selection.read","cache.write","storage.request"]
        let ticket=StoreGuestRunTicket(id:UUID(),profileID:UUID(),installation:installation,receipt:receipt,commandID:"extension:fixture/vscode",capabilities:capabilities,launchContext:.init(),macOSLease:live,liveLease:{live.withLock{$0}})
        XCTAssertTrue(ticket.consumeForStart())
        let scope=MacOSReviewedSQLiteReferenceController.Scope(installationID:try XCTUnwrap(UUID(uuidString:installation.id)),commandID:ticket.commandID,invocationID:ticket.id,generation:installation.generation)
        let handoff=try XCTUnwrap(MacOSReviewedSQLiteSourceHandoff(installationID:scope.installationID,commandID:scope.commandID,generation:scope.generation,virtualName:name,isVisible:{true}))
        XCTAssertTrue(handoff.select(file:file))
        let mailbox=MacOSReviewedViewSession.Mailbox(), observed=VSCodeBrokerObservation()
        let broker=MacOSReviewedDataBroker(transport:nil,allowVirtualSQLiteNames:allow,authorized:{false})
        let committed=OSAllocatedUnfairLock(initialState:-1)
        let appBody=Data("[]".utf8)
        let runtime=MacOSOwnedHelperProcess()
        let task=Task.detached { () throws -> Void in
            try MacOSReviewedViewSession.run(helper:URL(fileURLWithPath:helperPath),source:source,process:runtime,timeout:.seconds(10),capabilities:capabilities,
                storage:.init(cache:"[]",localStorage:"[]"),preferencesJSON:#"{"build":"Visual Studio Code","layout":"list","keepSectionOrder":true,"showGitBranch":false}"#,
                virtualSQLite:allow,broker:broker,mailbox:mailbox,isCurrent:{ticket.isCurrent()},canAdvance:{index in committed.withLock{$0 == index}},publish:{detail,revision in
                    Task { @MainActor in
                        do {
                            XCTAssertTrue(detail.effects?.isEmpty ?? true)
                            let requests=detail.dataRequests ?? []
                            try broker.validate(requests)
                            for request in requests where request.kind == .sqlite { observed.names.append(request.url ?? "");observed.statements.append(request.statement ?? "") }
                            let routes=try MacOSReviewedSQLiteBrokerRoute.prepareFrame(controller:handoff.controller,scope:scope,requests:requests,revision:revision,
                                bindScope:{handoff.bind(scope:$0)},isVisible:{true},isAuthorized:{ticket.allowsEffect(MacOSReviewedViewSession.selectedSQLite)})
                            try ticket.commitMacOSEffects([MacOSReviewedViewSession.capability,MacOSReviewedViewSession.selectedSQLite]) {
                                try broker.accept(requests,sqlite:{request in guard let route=routes[request.id] else {return nil};return {await route()}},desktop:{request in
                                    guard request.method == "applications" else {return .init(id:request.id,error:"denied")}
                                    return .init(id:request.id,status:200,headers:[:],body:appBody,url:"desktop")
                                })
                                let rows=detail.list?.rows.map(\.title) ?? []
                                print("VSCODE",allow,revision,"requests",requests.map{$0.kind.rawValue},"rows",rows,"dropdown",detail.list?.dropdown?.value ?? "-")
                                observed.rows=rows
                                if !cold && !observed.sentDropdown && requests.isEmpty && detail.list?.dropdown?.value == "All Types" {
                                    observed.sentDropdown=mailbox.submit(.action(.listDropdown("All Types")),revision:revision)
                                } else if (cold || observed.sentDropdown) && requests.isEmpty && rows.contains("beta") && (allow ? rows.contains("alpha") : !rows.contains("alpha")) {
                                    observed.completed=true;mailbox.submit(.finish,revision:revision)
                                }
                                committed.withLock{$0=revision}
                            }
                        } catch {observed.error=error;runtime.cancel(reporting:error)}
                    }
                })
        }
        defer {broker.stop();handoff.retire()}
        try await task.value
        XCTAssertNil(observed.error);XCTAssertTrue(observed.completed);XCTAssertEqual(observed.sentDropdown,!cold)
        XCTAssertTrue(observed.rows.contains("beta"));XCTAssertEqual(observed.rows.contains("alpha"),allow)
        XCTAssertEqual(observed.names.count,allow ? 1 : 0)
        XCTAssertTrue(observed.names.allSatisfy{$0.utf8.elementsEqual(name.utf8)})
        if allow {
            XCTAssertEqual(observed.statements.filter{$0.contains("json_extract(value, '$.entries')") && $0.contains("FROM ItemTable")}.count,1)
            XCTAssertNil(handoff.controller.prepare(scope:scope,virtualName:String(name.dropFirst())))
            var changed=scope;changed = .init(installationID:scope.installationID,commandID:scope.commandID,invocationID:UUID(),generation:scope.generation)
            XCTAssertNil(handoff.controller.prepare(scope:changed,virtualName:name))
        }
        handoff.retire();XCTAssertNil(handoff.controller.prepare(scope:scope,virtualName:name))
        print("VSCODE broker fixture PASS cold",cold,"virtual",allow,"rows",observed.rows,"queries",observed.names.count)
    }
}

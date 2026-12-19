import Foundation
import XCTest
import os
@testable import KeylaneCore

final class MacOSStoreRuntimeSlotTests: XCTestCase {
    func testRetirementCancelsAndDrainsOrdinaryAndToolRunsPermanently() async throws {
        let installation = UUID()
        for authorization in [nil, UUID()] as [UUID?] {
            let slot = MacOSStoreRuntimeSlot()
            let state = OSAllocatedUnfairLock(initialState: (started: false, drained: false))
            let run = Task {
                try await slot.run(installation: installation, generation: 3, authorization: authorization) {
                    state.withLock { $0.started = true }
                    do {
                        try await Task.sleep(for: .seconds(10))
                        XCTFail("retirement never cancelled the active task")
                    } catch is CancellationError {
                        // A guest may still need to reap its helper and return a late result.
                        await Task.yield()
                        state.withLock { $0.drained = true }
                    }
                }
            }
            defer { run.cancel() }
            for _ in 0..<500 {
                if state.withLock({ $0.started }) { break }
                try await Task.sleep(for: .milliseconds(2))
            }
            guard state.withLock({ $0.started }) else { XCTFail("slot never occupied"); return }
            await slot.retireAndWait()
            XCTAssertTrue(state.withLock { $0.drained })
            do { try await run.value; XCTFail("late result escaped") }
            catch MacOSExtensionRunAdmission.Failure.retired {}
            await slot.retireAndWait()
            do {
                try await slot.run(installation: installation, generation: 4, authorization: authorization) {
                    XCTFail("retired slot invoked the operation")
                }
                XCTFail("retired slot admitted another run")
            } catch MacOSExtensionRunAdmission.Failure.retired {}
            try await MacOSStoreRuntimeSlot().run(installation: installation, generation: 3, authorization: authorization) {}
        }
    }

    func testToolAndOrdinaryCommandsShareOneProfileSlotAndRevokeExactGrant() async throws {
        let slot = MacOSStoreRuntimeSlot()
        let installation = UUID(), authorization = UUID()
        let state = OSAllocatedUnfairLock(initialState: (started: false, finished: false))
        let tool = Task {
            try await slot.run(installation: installation, generation: 3, authorization: authorization) {
                state.withLock { $0.started = true }
                defer { state.withLock { $0.finished = true } }
                try await Task.sleep(for: .seconds(10))
            }
        }
        defer { tool.cancel() }
        for _ in 0..<250 {
            if state.withLock({ $0.started }) { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        guard state.withLock({ $0.started }) else { XCTFail("slot never occupied"); return }
        await slot.revokeTool(installation: installation, authorization: UUID())
        await slot.revokeTool(installation: installation, before: 3)
        do {
            try await slot.run(installation: UUID(), generation: 1) {}
            XCTFail("regular command overlapped a Tool")
        } catch MacOSExtensionRunAdmission.Failure.busy {}
        XCTAssertFalse(state.withLock { $0.finished })
        await slot.revokeTool(installation: installation, authorization: authorization)
        do { try await tool.value; XCTFail("revoked tool succeeded") } catch is CancellationError {}
        XCTAssertTrue(state.withLock { $0.finished })
        try await slot.run(installation: UUID(), generation: 1) {}
    }
}

import Foundation
import XCTest
import os
@testable import KeylaneCore

final class MacOSReviewedBrowserTests: XCTestCase {
    typealias Session = MacOSReviewedBrowserSession

    private func document(_ url: String = "https://fixture.example/private/path?token=example#section") throws -> Session.Document {
        try XCTUnwrap(Session.Document(connection: UUID(), generation: UUID(), url: XCTUnwrap(URL(string: url))))
    }

    private func read(_ json: String = #"{"format":"text"}"#) throws -> Session.Read {
        try JSONDecoder().decode(Session.Read.self, from: Data(json.utf8))
    }

    func testApprovedDocumentOnlyEmitsOriginAndBoundedText() async throws {
        let doc = try document()
        let session = Session { _, body in .init(document: doc, text: body ? "Synthetic page" : nil) }
        let before = await session.tabs { true }
        XCTAssertNil(before)
        await session.approve(doc)
        let response = await session.tabs { true }
        let data = try XCTUnwrap(response)
        let tabs = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(tabs[0]["url"] as? String, "https://fixture.example")
        XCTAssertEqual(Set(tabs[0].keys), ["id", "url", "active"])
        let body = await session.text(try read(#"{"tabId":1,"format":"text"}"#)) { true }
        XCTAssertEqual(try JSONDecoder().decode(String.self, from: XCTUnwrap(body)), "Synthetic page")
        let foreign = await session.text(try read(#"{"tabId":90}"#)) { true }
        XCTAssertNil(foreign)
    }

    func testNoConnectionNoGrantAndNoPrivilege() async throws {
        let doc = try document()
        let absent = Session()
        await absent.approve(doc)
        let unsupported = await absent.tabs { true }
        XCTAssertNil(unsupported)
        let session = Session { _, _ in XCTFail("Denied requests must not reach the connector"); return nil }
        await session.approve(doc)
        let denied = await session.text(try read()) { false }
        XCTAssertNil(denied)
        await session.revoke()
        let revoked = await session.tabs { true }
        XCTAssertNil(revoked)
    }

    func testSameOriginNavigationAndRevocationDiscardTheRead() async throws {
        let doc = try document()
        let next = try XCTUnwrap(Session.Document(connection: doc.connection, generation: UUID(), url: doc.origin))
        let work = OSAllocatedUnfairLock(initialState: 0)
        let navigated = Session { _, body in
            let call = work.withLock { $0 += 1; return $0 }
            return .init(document: call == 3 ? next : doc, text: body ? "old page" : nil)
        }
        await navigated.approve(doc)
        let stale = await navigated.text(try read()) { true }
        XCTAssertNil(stale)
        XCTAssertEqual(work.withLock { $0 }, 3)
        let live = OSAllocatedUnfairLock(initialState: true)
        let revoked = Session { _, body in
            if body { live.withLock { $0 = false } }
            return .init(document: doc, text: body ? "revoked page" : nil)
        }
        await revoked.approve(doc)
        let revokedResult = await revoked.text(try read()) { live.withLock { $0 } }
        XCTAssertNil(revokedResult)
    }

    func testSourceAndProtocolRejectUnapprovedForms() throws {
        XCTAssertNil(Session.Document(connection: UUID(), generation: UUID(), url: try XCTUnwrap(URL(string: "http://fixture.example"))))
        XCTAssertNil(Session.Document(connection: UUID(), generation: UUID(), url: try XCTUnwrap(URL(string: "https://user:secret@fixture.example"))))
        XCTAssertThrowsError(try read(#"{"format":"html"}"#))
        XCTAssertThrowsError(try read(#"{"format":"markdown"}"#))
        XCTAssertThrowsError(try read(#"{"cssSelector":"body"}"#))
        XCTAssertThrowsError(try read(#"{"tabId":0}"#))
        XCTAssertThrowsError(try read(#"{"tabId":-1}"#))
    }

    func testSafariApprovalCannotBeReboundAndRepliesStayInScope() async throws {
        let id = UUID(), otherID = UUID()
        func makeApproval(_ id: UUID, url: String = "https://fixture.example") throws -> MacOSReviewedSafariConnection.Approval {
            let bytes = try JSONSerialization.data(withJSONObject: ["id": id.uuidString, "origin": url])
            return try JSONDecoder().decode(MacOSReviewedSafariConnection.Approval.self, from: bytes)
        }
        XCTAssertThrowsError(try makeApproval(id, url: "https://fixture.example/private"))
        let mode = OSAllocatedUnfairLock(initialState: 0)
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let live = OSAllocatedUnfairLock(initialState: true)
        let connection = MacOSReviewedSafariConnection(isConnected: { live.withLock { $0 } }) { request in
            calls.withLock { $0 += 1 }
            var reply = ["id": request.id.uuidString, "origin": "https://fixture.example"]
            if request.includeText {
                reply["text"] = "Synthetic Safari page"
                switch mode.withLock({ $0 }) {
                case 1: reply["id"] = otherID.uuidString
                case 2: reply["origin"] = "https://wrong.fixture.example"
                case 3: reply["text"] = String(repeating: "x", count: 3073)
                case 4: live.withLock { $0 = false }
                default: break
                }
            }
            return try? JSONSerialization.data(withJSONObject: reply)
        }
        let approval = try makeApproval(id)
        let bound = await connection.session(approval: approval)
        let first = try XCTUnwrap(bound)
        let replay = await connection.session(approval: approval)
        XCTAssertNil(replay)
        let text = await first.text(try read()) { true }
        XCTAssertEqual(try JSONDecoder().decode(String.self, from: XCTUnwrap(text)), "Synthetic Safari page")
        for failure in 1...4 {
            mode.withLock { $0 = failure }
            let refused = await first.text(try read()) { true }
            XCTAssertNil(refused)
        }
        live.withLock { $0 = true }
        let next = await connection.session(approval: try makeApproval(otherID))
        XCTAssertNotNil(next)
        let count = calls.withLock { $0 }
        let old = await first.tabs { true }
        XCTAssertNil(old)
        await connection.revoke()
        let revoked = await next?.tabs { true }
        XCTAssertNil(revoked)
        XCTAssertEqual(calls.withLock { $0 }, count)
    }
}

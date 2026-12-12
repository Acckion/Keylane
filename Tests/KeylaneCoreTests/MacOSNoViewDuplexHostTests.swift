import Foundation
import XCTest
@testable import KeylaneCore

final class MacOSNoViewDuplexHostTests: XCTestCase {
    func testSyntheticRequestReplyAndCompletion() throws {
        let session = UUID(); var host = MacOSNoViewDuplexHost(session: session)
        var guest = MacOSNoViewDuplexCodec(role: .guest, session: session)
        let bytes = try guest.encode(.init(kind: .request, id: 1, payload: Data("request".utf8)))
        XCTAssertEqual(try host.receive(bytes), .request(id: 1, payload: Data("request".utf8)))
        let reply = try XCTUnwrap(host.complete(id: 1, payload: Data("reply".utf8)))
        XCTAssertEqual(try guest.accept(reply), .deliver(.init(kind: .reply, id: 1, payload: Data("reply".utf8))))
        XCTAssertNil(try host.complete(id: 1, payload: Data("late".utf8)))
        XCTAssertEqual(try host.receive(guest.encode(.init(kind: .finish, id: nil, payload: nil))), .finish)
        XCTAssertNil(try host.complete(id: 1, payload: Data()))
    }
    func testCancelRetiresLateCompletionAndPreservesNextRequest() throws {
        let session = UUID(); var host = MacOSNoViewDuplexHost(session: session)
        var guest = MacOSNoViewDuplexCodec(role: .guest, session: session)
        _ = try host.receive(guest.encode(.init(kind: .request, id: 1, payload: Data([1]))))
        XCTAssertEqual(try host.receive(guest.encode(.init(kind: .cancel, id: 1, payload: nil))), .cancel(id: 1))
        XCTAssertNil(try host.complete(id: 1, payload: Data("retired".utf8)))
        XCTAssertEqual(try host.receive(guest.encode(.init(kind: .request, id: 2, payload: Data([2])))), .request(id: 2, payload: Data([2])))
        XCTAssertNil(try host.complete(id: 1, payload: Data([9])))
        let response = try XCTUnwrap(host.complete(id: 2, payload: Data([3])))
        XCTAssertEqual(try guest.accept(response), .deliver(.init(kind: .reply, id: 2, payload: Data([3]))))
    }
    func testCrossingRetireAndInvalidFrames() throws {
        let session = UUID(); var host = MacOSNoViewDuplexHost(session: session)
        var guest = MacOSNoViewDuplexCodec(role: .guest, session: session)
        let request = try guest.encode(.init(kind: .request, id: 1, payload: Data([1])))
        XCTAssertThrowsError(try host.receive(request.dropLast()))
        _ = try host.receive(request)
        let reply = try XCTUnwrap(host.complete(id: 1, payload: Data("private".utf8)))
        let cancel = try guest.encode(.init(kind: .cancel, id: 1, payload: nil))
        XCTAssertEqual(try host.receive(cancel), .discard(id: 1))
        XCTAssertEqual(try guest.accept(reply), .discard(id: 1))
        XCTAssertThrowsError(try host.receive(cancel))
        _ = try host.receive(guest.encode(.init(kind: .request, id: 2, payload: Data([2]))))
        host.retire()
        XCTAssertNil(try host.complete(id: 2, payload: Data("late".utf8)))
        XCTAssertThrowsError(try host.receive(guest.encode(.init(kind: .cancel, id: 2, payload: nil))))
    }
    func testOversizeReplyDoesNotRetireRequest() throws {
        let session = UUID(); var host = MacOSNoViewDuplexHost(session: session)
        var guest = MacOSNoViewDuplexCodec(role: .guest, session: session)
        _ = try host.receive(guest.encode(.init(kind: .request, id: 1, payload: Data([1]))))
        XCTAssertThrowsError(try host.complete(id: 1, payload: Data(count: MacOSNoViewDuplexCodec.maxPayload + 1)))
        XCTAssertNotNil(try host.complete(id: 1, payload: Data([2])))
    }
}

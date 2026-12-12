import Foundation
import XCTest
@testable import KeylaneCore

final class MacOSNoViewDuplexCodecTests: XCTestCase {
    func testRequestReplyCancelAndFinish() throws {
        let session = UUID()
        var guest = MacOSNoViewDuplexCodec(role: .guest, session: session)
        var host = MacOSNoViewDuplexCodec(role: .host, session: session)
        let request = MacOSNoViewDuplexCodec.Frame(kind: .request, id: 1, payload: Data("synthetic".utf8))
        let bytes = try guest.encode(request)
        XCTAssertEqual(try host.accept(bytes), .deliver(request))
        XCTAssertThrowsError(try host.accept(bytes))
        XCTAssertThrowsError(try guest.encode(.init(kind: .request, id: 2, payload: Data([1]))))
        let cancel = try guest.encode(.init(kind: .cancel, id: 1, payload: nil))
        XCTAssertEqual(try host.accept(cancel), .deliver(.init(kind: .cancel, id: 1, payload: nil)))
        XCTAssertThrowsError(try host.encode(.init(kind: .reply, id: 1, payload: Data())))
        let next = try guest.encode(.init(kind: .request, id: 2, payload: Data([2])))
        XCTAssertEqual(try host.accept(next), .deliver(.init(kind: .request, id: 2, payload: Data([2]))))
        let reply = try host.encode(.init(kind: .reply, id: 2, payload: Data("mock".utf8)))
        XCTAssertEqual(try guest.accept(reply), .deliver(.init(kind: .reply, id: 2, payload: Data("mock".utf8))))
        let end = try guest.encode(.init(kind: .finish, id: nil, payload: nil))
        XCTAssertEqual(try host.accept(end), .deliver(.init(kind: .finish, id: nil, payload: nil)))
        XCTAssertThrowsError(try host.encode(.init(kind: .reply, id: 2, payload: Data())))
    }
    func testCancelAndReplyCrossWithoutPublishingRetiredPayload() throws {
        let session = UUID()
        var guest = MacOSNoViewDuplexCodec(role: .guest, session: session)
        var host = MacOSNoViewDuplexCodec(role: .host, session: session)
        let first = try guest.encode(.init(kind: .request, id: 1, payload: Data([1])))
        _ = try host.accept(first)
        let reply = try host.encode(.init(kind: .reply, id: 1, payload: Data("retired".utf8)))
        let cancel = try guest.encode(.init(kind: .cancel, id: 1, payload: nil))
        let unknownID = String(decoding: reply, as: UTF8.self).replacingOccurrences(of: "\"id\":1", with: "\"id\":9")
        XCTAssertThrowsError(try guest.accept(Data(unknownID.utf8)))
        XCTAssertEqual(try guest.accept(reply), .discard(id: 1))
        XCTAssertEqual(try host.accept(cancel), .discard(id: 1))
        XCTAssertThrowsError(try guest.accept(reply))
        XCTAssertThrowsError(try host.accept(cancel))
        let second = try guest.encode(.init(kind: .request, id: 2, payload: Data([2])))
        _ = try host.accept(second)
        let response = try host.encode(.init(kind: .reply, id: 2, payload: Data("safe".utf8)))
        XCTAssertEqual(try guest.accept(response), .deliver(.init(kind: .reply, id: 2, payload: Data("safe".utf8))))
        let finish = try guest.encode(.init(kind: .finish, id: nil, payload: nil))
        _ = try host.accept(finish)
    }
    func testCancelFirstThenPriorReplyAfterFinish() throws {
        let session = UUID()
        var guest = MacOSNoViewDuplexCodec(role: .guest, session: session)
        var host = MacOSNoViewDuplexCodec(role: .host, session: session)
        _ = try host.accept(guest.encode(.init(kind: .request, id: 1, payload: Data([1]))))
        let cancel = try guest.encode(.init(kind: .cancel, id: 1, payload: nil))
        let crossedReply = try host.encode(.init(kind: .reply, id: 1, payload: Data("private".utf8)))
        XCTAssertEqual(try host.accept(cancel), .discard(id: 1))
        let finish = try guest.encode(.init(kind: .finish, id: nil, payload: nil))
        _ = try host.accept(finish)
        XCTAssertEqual(try guest.accept(crossedReply), .discard(id: 1))
        XCTAssertThrowsError(try guest.accept(crossedReply))
    }
    func testLateReplyDoesNotConsumeNewPendingRequest() throws {
        let session = UUID()
        var guest = MacOSNoViewDuplexCodec(role: .guest, session: session)
        var host = MacOSNoViewDuplexCodec(role: .host, session: session)
        _ = try host.accept(guest.encode(.init(kind: .request, id: 1, payload: Data([1]))))
        let oldReply = try host.encode(.init(kind: .reply, id: 1, payload: Data("retired".utf8)))
        let cancel = try guest.encode(.init(kind: .cancel, id: 1, payload: nil))
        let request = try guest.encode(.init(kind: .request, id: 2, payload: Data([2])))
        XCTAssertEqual(try host.accept(cancel), .discard(id: 1))
        _ = try host.accept(request)
        XCTAssertEqual(try guest.accept(oldReply), .discard(id: 1))
        let reply = try host.encode(.init(kind: .reply, id: 2, payload: Data([3])))
        XCTAssertEqual(try guest.accept(reply), .deliver(.init(kind: .reply, id: 2, payload: Data([3]))))
    }
    func testRetiredIDsAreBoundedByRequestLimit() throws {
        let session = UUID()
        var guest = MacOSNoViewDuplexCodec(role: .guest, session: session)
        var host = MacOSNoViewDuplexCodec(role: .host, session: session)
        for id in 1...MacOSNoViewDuplexCodec.maxRequests {
            _ = try host.accept(guest.encode(.init(kind: .request, id: id, payload: Data([1]))))
            _ = try host.accept(guest.encode(.init(kind: .cancel, id: id, payload: nil)))
        }
        XCTAssertThrowsError(try guest.encode(.init(kind: .request, id: 65, payload: Data([1]))))
        _ = try host.accept(guest.encode(.init(kind: .finish, id: nil, payload: nil)))
    }
    func testUntrustedFramesAndTransactionalBounds() throws {
        let session = UUID()
        var guest = MacOSNoViewDuplexCodec(role: .guest, session: session)
        var host = MacOSNoViewDuplexCodec(role: .host, session: session)
        let frame = MacOSNoViewDuplexCodec.Frame(kind: .request, id: 1, payload: Data([1]))
        let valid = try guest.encode(frame)
        XCTAssertThrowsError(try host.accept(valid.dropLast()))
        let duplicate = String(decoding: valid, as: UTF8.self).replacingOccurrences(of: "\"version\":1", with: "\"version\":1,\"version\":1")
        XCTAssertThrowsError(try host.accept(Data(duplicate.utf8)))
        let unknown = String(decoding: valid, as: UTF8.self).replacingOccurrences(of: "\"version\":1", with: "\"version\":1,\"unknown\":true")
        XCTAssertThrowsError(try host.accept(Data(unknown.utf8)))
        var other = MacOSNoViewDuplexCodec(role: .guest, session: UUID())
        XCTAssertThrowsError(try host.accept(other.encode(frame)))
        XCTAssertEqual(try host.accept(valid), .deliver(frame))
        XCTAssertThrowsError(try host.encode(.init(kind: .reply, id: 1, payload: Data(count: MacOSNoViewDuplexCodec.maxPayload + 1))))
        let reply = try host.encode(.init(kind: .reply, id: 1, payload: Data()))
        XCTAssertEqual(try guest.accept(reply), .deliver(.init(kind: .reply, id: 1, payload: Data())))
    }
    func testRequestLimitAndDirection() throws {
        let session = UUID()
        var guest = MacOSNoViewDuplexCodec(role: .guest, session: session)
        var host = MacOSNoViewDuplexCodec(role: .host, session: session)
        XCTAssertThrowsError(try host.encode(.init(kind: .request, id: 1, payload: Data([1]))))
        for id in 1...MacOSNoViewDuplexCodec.maxRequests {
            let request = try guest.encode(.init(kind: .request, id: id, payload: Data([1])))
            _ = try host.accept(request)
            let reply = try host.encode(.init(kind: .reply, id: id, payload: Data()))
            _ = try guest.accept(reply)
        }
        XCTAssertThrowsError(try guest.encode(.init(kind: .request, id: 65, payload: Data([1]))))
    }
}

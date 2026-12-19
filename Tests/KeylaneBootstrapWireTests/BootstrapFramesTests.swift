import Foundation
import XCTest
@testable import KeylaneBootstrapWire

final class BootstrapFramesTests: XCTestCase {
    func testRoundTripAndTerminalFailures() throws {
        let source = Data((0..<1000).map { UInt8($0 % 251) })
        var sender = try BootstrapFrames.Sender(source), frames = [Data]()
        while let frame = sender.next() { XCTAssertLessThanOrEqual(frame.count, 512); frames.append(frame) }
        var receiver = BootstrapFrames.Receiver()
        for frame in frames.dropLast() { XCTAssertNil(try receiver.accept(frame)) }
        XCTAssertEqual(try receiver.accept(frames.last!), source)
        XCTAssertThrowsError(try receiver.accept(frames.last!))
        var failed = BootstrapFrames.Receiver()
        _ = try failed.accept(frames[0]); _ = try failed.accept(frames[1])
        XCTAssertThrowsError(try failed.accept(frames[1]))
        XCTAssertThrowsError(try failed.accept(frames[2]))
        var tiny = BootstrapFrames.Receiver(); _ = try tiny.accept(frames[0])
        XCTAssertThrowsError(try tiny.accept(Data("D 1 AQ==\n".utf8)))
        XCTAssertThrowsError(try tiny.accept(frames[1]))
    }
}

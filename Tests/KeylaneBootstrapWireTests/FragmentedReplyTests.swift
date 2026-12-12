import Foundation
import XCTest
@testable import KeylaneBootstrapWire

final class FragmentedReplyTests: XCTestCase {
 func testRoundTripAndRetirement() throws {
  let session=UUID(), body=Data((0..<65_536).map{UInt8($0%251)})
  var sender=try FragmentedReply.Sender(session:session,id:1,body:body),frames=[Data]()
  while let x=sender.next(){XCTAssertLessThanOrEqual(x.count,512);frames.append(x)}
  var receiver=try FragmentedReply.Receiver(session:session,id:1)
  for x in frames.dropLast(){XCTAssertNil(try receiver.accept(x))}
  XCTAssertEqual(try receiver.accept(frames.last!),body)
  XCTAssertThrowsError(try receiver.accept(frames.last!))
  var retired=try FragmentedReply.Receiver(session:session,id:1);_ = try retired.accept(frames[0]);_ = try retired.accept(frames[1]);retired.retire()
  XCTAssertThrowsError(try retired.accept(frames.last!))
 }
 func testWrongSessionIDMalformedOrderAndLimits() throws {
  let session=UUID();var sender=try FragmentedReply.Sender(session:session,id:2,body:Data("private".utf8)),frames=[Data]()
  while let x=sender.next(){frames.append(x)}
  var wrong=try FragmentedReply.Receiver(session:session,id:3)
  for x in frames.dropLast(){XCTAssertNil(try wrong.accept(x))};XCTAssertThrowsError(try wrong.accept(frames.last!));XCTAssertThrowsError(try wrong.accept(frames.last!))
  var other=try FragmentedReply.Receiver(session:UUID(),id:2)
  for x in frames.dropLast(){XCTAssertNil(try other.accept(x))};XCTAssertThrowsError(try other.accept(frames.last!))
  var corrupt=try FragmentedReply.Receiver(session:session,id:2)
  let header=String(decoding:frames[0],as:UTF8.self);let parts=header.split(separator:" ");let bad=header.replacingOccurrences(of:String(parts[2]).trimmingCharacters(in:.whitespacesAndNewlines),with:String(repeating:"0",count:64))
  _ = try corrupt.accept(Data(bad.utf8));for x in frames.dropFirst().dropLast(){_ = try corrupt.accept(x)}
  XCTAssertThrowsError(try corrupt.accept(frames.last!));XCTAssertThrowsError(try corrupt.accept(frames.last!))
  var reordered=try FragmentedReply.Receiver(session:session,id:2);_ = try reordered.accept(frames[0]);XCTAssertThrowsError(try reordered.accept(Data("D 2 YQ==\n".utf8)));XCTAssertThrowsError(try reordered.accept(frames[1]))
  var big=try FragmentedReply.Receiver(session:session,id:2);XCTAssertThrowsError(try big.accept(Data("B 999999 \(String(repeating:"0",count:64))\n".utf8)))
  XCTAssertThrowsError(try FragmentedReply.Sender(session:session,id:1,body:Data(count:FragmentedReply.bodyLimit+1)))
 }
}

import XCTest
@testable import KeylaneCore

final class InlineArgumentTests: XCTestCase {
    func testQuicklinkPreservesQueryAndEncodesArgument() throws {
        let link = try QuicklinkTemplate(#"https://example.org/?q={argument name="App"}"#)
        XCTAssertEqual(link.parameters.map(\.title), ["App"])
        let named = try XCTUnwrap(InlineArgument.named(link.parameters, ["hello & 中文"]))
        XCTAssertEqual(URLComponents(url: try link.url(values: named), resolvingAgainstBaseURL: false)?.queryItems?.first?.value, "hello & 中文")
        XCTAssertNil(InlineArgument.named(link.parameters, [""]))
        XCTAssertNil(InlineArgument.named(link.parameters, []))
    }

    func testRepeatedNamedArgumentAndDefault() throws {
        let plan = try DynamicTemplate(#"{argument name="x"} {argument name="x"} {argument name="y" default="OK"}"#).plan()
        let values = try XCTUnwrap(InlineArgument.named(plan.arguments, ["a b", ""]))
        XCTAssertEqual(try plan.resolve(values).text, "a b a b OK")
    }

    func testFieldTraversalPreservesCommandSlot() {
        for count in 1...3 {
            XCTAssertEqual(InlineArgument.destination(from: 0, count: count, left: true, tab: false), -1)
            XCTAssertEqual(InlineArgument.destination(from: count - 1, count: count, left: false, tab: true), -1)
            XCTAssertNil(InlineArgument.destination(from: count - 1, count: count, left: false, tab: false))
            for index in 1..<count {
                XCTAssertEqual(InlineArgument.destination(from: index, count: count, left: true, tab: false), index - 1)
                XCTAssertEqual(InlineArgument.destination(from: index - 1, count: count, left: false, tab: true), index)
            }
        }
    }

    func testChoiceUsesWireValue() {
        let field = InlineArgument("模式", choices: [.init("严格", "1")])
        XCTAssertTrue(field.accepts("1"))
        XCTAssertFalse(field.accepts("严格"))
        XCTAssertFalse(field.accepts(""))
        XCTAssertTrue(InlineArgument("密码", required: false, secure: true).accepts(""))
    }
}

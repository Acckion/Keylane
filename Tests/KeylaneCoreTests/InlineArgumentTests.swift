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

    func testLongQueryAndThreeFieldsIncludingPickerFit() {
        let remaining: CGFloat = 760 - 38 - 22 - 240 - 22 - 3 * 12
        let picker = InlineArgument("选择长选项", choices: [.init(String(repeating: "长", count: 60), "a")])
        XCTAssertTrue(picker.accepts("a"))
        let widths = InlineArgument.widths([390, 390, 390], available: remaining)
        XCTAssertEqual(widths.count, 3)
        XCTAssertGreaterThan(widths.min()!, 100)
        XCTAssertLessThanOrEqual(widths.reduce(0, +) + 14, remaining)
        XCTAssertEqual(InlineArgument.widths([48, 390, 390], available: 362), [48, 150, 150])
    }

    func testInvalidCalculationThenRetryDeliversOnlyOnce() throws {
        let plan = try DynamicTemplate("结果 {calculator}").plan()
        var deliveries: [String] = []
        var draft = InlineArgumentDraft(values: ["1 +"])
        let first = try XCTUnwrap(draft.begin())
        XCTAssertNil(draft.begin())
        XCTAssertThrowsError(try InlineArgument.render(plan, values: draft.values) {
            deliveries.append($0.text)
            return true
        })
        XCTAssertTrue(draft.finish(first, success: false))
        XCTAssertEqual(draft.values, ["1 +"])
        XCTAssertTrue(deliveries.isEmpty)
        draft.values[0] = "1 + 2"
        let retry = try XCTUnwrap(draft.begin())
        XCTAssertFalse(draft.finish(first, success: true))
        XCTAssertEqual(draft.values, ["1 + 2"])
        let success = try InlineArgument.render(plan, values: draft.values) {
            deliveries.append($0.text)
            return true
        }
        XCTAssertTrue(success)
        XCTAssertTrue(draft.finish(retry, success: success))
        XCTAssertFalse(draft.finish(retry, success: success))
        XCTAssertTrue(draft.values.isEmpty)
        XCTAssertNil(draft.begin())
        XCTAssertEqual(deliveries, ["结果 3"])
        XCTAssertFalse(try InlineArgument.render(plan, values: ["3"]) { _ in false })
    }

    func testChoiceUsesWireValue() {
        let field = InlineArgument("模式", choices: [.init("严格", "1")])
        XCTAssertTrue(field.accepts("1"))
        XCTAssertFalse(field.accepts("严格"))
        XCTAssertFalse(field.accepts(""))
        XCTAssertTrue(InlineArgument("密码", required: false, secure: true).accepts(""))
    }
}

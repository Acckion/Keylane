import Foundation
import XCTest
@testable import KeylaneCore

final class FormTextAreaProductTests: XCTestCase {
    func testMultilineEditsAndSubmissionThroughActualSession() throws {
        let env = ProcessInfo.processInfo.environment
        guard let bundle = env["TEXTAREA_BUNDLE"], let helper = env["TEXTAREA_HELPER"] else { throw XCTSkip("Supply synthetic product fixture") }
        typealias View = MacOSReviewedViewSession
        let source = try String(contentsOfFile: bundle, encoding: .utf8)
        let mailbox = View.Mailbox()
        let values: [String: View.FieldValue] = ["area": .text("Edited\n中文"), "seed": .text("other\nline"), "empty": .text("")]
        var launch = StoreGuestLaunchContext(); launch.mode = .view
        try View.run(helper: URL(fileURLWithPath: helper), source: source, process: MacOSOwnedHelperProcess(), timeout: .seconds(8), capabilities: ["view.render"], launch: launch, mailbox: mailbox, isCurrent: { true }, publish: { frame, revision in
            XCTAssertTrue((frame.effects ?? []).isEmpty && (frame.dataRequests ?? []).isEmpty)
            if revision == 3 {
                let result = try JSONDecoder().decode([String: View.FieldValue].self, from: Data(frame.markdown.utf8))
                XCTAssertEqual(result, values); XCTAssertTrue(mailbox.submit(.finish, revision: revision)); return
            }
            let form = try XCTUnwrap(frame.form), area = try XCTUnwrap(form.fields.first { $0.id == "area" })
            let seed = try XCTUnwrap(form.fields.first { $0.id == "seed" })
            XCTAssertEqual(area.kind, .area); XCTAssertEqual(area.enableMarkdown, true)
            let action = try XCTUnwrap(frame.actions.first).id
            let event: View.Event
            switch revision {
            case 0:
                XCTAssertEqual(area.initial, .text("Initial\nline")); XCTAssertEqual(seed.initial, .text("first\nsecond"))
                XCTAssertFalse(View.Event.formEdit("area", value: .text(String(repeating:"x", count:4097))).allowed(in: frame))
                XCTAssertFalse(View.Event.formEdit("area", value: .toggle(true)).allowed(in: frame))
                event = .formEdit("area", value: values["area"]!)
            case 1: XCTAssertEqual(area.initial, values["area"]); event = .formEdit("seed", value: values["seed"]!)
            case 2: XCTAssertEqual(seed.initial, values["seed"]); event = .formSubmit(action, values: values)
            default: throw NSError(domain:"unexpected TextArea revision", code:revision)
            }
            XCTAssertTrue(event.allowed(in: frame)); XCTAssertTrue(mailbox.submit(.action(event), revision: revision))
        })
    }
}

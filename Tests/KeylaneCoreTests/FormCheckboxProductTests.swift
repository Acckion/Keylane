import Foundation
import XCTest
@testable import KeylaneCore

final class FormCheckboxProductTests: XCTestCase {
    func testCheckboxTypedEditsAndValidationThroughActualSession() throws {
        let env = ProcessInfo.processInfo.environment
        guard let bundle = env["CHECKBOX_BUNDLE"], let helper = env["CHECKBOX_HELPER"] else {
            throw XCTSkip("Supply the synthetic checkbox product fixture")
        }
        typealias View = MacOSReviewedViewSession
        let contents = try String(contentsOfFile: bundle, encoding: .utf8)
        let mailbox = View.Mailbox()
        let checked: [String: View.FieldValue] = [
            "checked": .toggle(true), "empty": .toggle(false), "seed": .toggle(true), "text": .text("Changed")
        ]
        var launch = StoreGuestLaunchContext()
        launch.mode = .view
        try View.run(helper: URL(fileURLWithPath: helper), source: contents, process: MacOSOwnedHelperProcess(),
                     timeout: .seconds(8), capabilities: ["view.render"], launch: launch, mailbox: mailbox,
                     isCurrent: { true }, publish: { frame, revision in
            XCTAssertTrue((frame.effects ?? []).isEmpty && (frame.dataRequests ?? []).isEmpty)
            if revision == 6 {
                let decoded = try JSONDecoder().decode([String: View.FieldValue].self, from: Data(frame.markdown.utf8))
                XCTAssertEqual(decoded, checked)
                XCTAssertTrue(mailbox.submit(.finish, revision: revision))
                return
            }
            let form = try XCTUnwrap(frame.form)
            let action = try XCTUnwrap(frame.actions.first).id
            let flag = try XCTUnwrap(form.fields.first)
            XCTAssertEqual(flag.checkboxGroupTitle, "Group title")
            XCTAssertEqual(flag.title, "Checkbox label")
            let event: View.Event
            switch revision {
            case 0:
                XCTAssertEqual(flag.initial, .toggle(true))
                XCTAssertFalse(View.Event.formEdit("checked", value: .text("false")).allowed(in: frame))
                event = .formEdit("checked", value: .toggle(false))
            case 1:
                XCTAssertEqual(flag.initial, .toggle(false))
                XCTAssertEqual(flag.error, "Must be checked")
                XCTAssertFalse(View.Event.formSubmit(action, values: checked).allowed(in: frame))
                event = .formEdit("text", value: .text("Changed"))
            case 2: event = .formEdit("seed", value: .toggle(false))
            case 3: event = .formEdit("seed", value: .toggle(true))
            case 4: event = .formEdit("checked", value: .toggle(true))
            case 5: event = .formSubmit(action, values: checked)
            default: throw NSError(domain: "unexpected synthetic form revision", code: revision)
            }
            XCTAssertTrue(event.allowed(in: frame))
            XCTAssertTrue(mailbox.submit(.action(event), revision: revision))
        })
    }
}

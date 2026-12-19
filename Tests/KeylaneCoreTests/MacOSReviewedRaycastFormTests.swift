import Foundation
import XCTest
@testable import KeylaneCore

final class MacOSReviewedRaycastFormTests: XCTestCase {
    typealias Session = MacOSReviewedViewSession

    private func decode(_ source: String) throws -> Session.Detail {
        try JSONDecoder().decode(Session.Detail.self, from: Data(source.utf8))
    }

    private let fixture = """
    {"pageID":1,"markdown":"","actions":[{"id":"save","title":"Save","style":"regular","submitsForm":true},
    {"id":"pick","title":"Pick","style":"regular","date":{"type":"date","min":"2026-11-01","max":"2026-11-30"}}],
    "form":{"fields":[
      {"id":"title","kind":"text","value":"Draft","observesChange":true,"observesBlur":true},
      {"id":"secret","kind":"password","observesChange":true,"observesBlur":true},
      {"id":"pick","kind":"date","date":{"type":"date","min":"2026-11-01","max":"2026-11-30"},"observesChange":true,"observesBlur":false},
      {"id":"file","kind":"file","observesChange":true,"observesBlur":false}
    ]}}
    """

    #if KEYLANE_LOCAL_STORE_TEST
    func testTrialPasswordRequiresForegroundLaunchAndDeclaredHandlers() throws {
        func snapshot(_ kind: String = "password", change: Bool = true, seed: String = "seed", mount: Int = 1) throws -> Session.Detail {
            try decode(#"""
            {"pageID":1,"markdown":"","actions":[],"form":{"fields":[
              {"id":"p","kind":"\#(kind)","secure":{"mount":\#(mount),"seed":"\#(seed)","controlled":false},
               "observesChange":\#(change),"observesFocus":true,"observesBlur":false}
            ]}}
            """#)
        }
        let frame = try snapshot()
        let form = try XCTUnwrap(frame.form)
        XCTAssertTrue(form.valid)
        XCTAssertNil(form.fields.first?.value)
        XCTAssertEqual(form.fields.first?.initial, .text("seed"))
        let remounted = try XCTUnwrap(try snapshot(mount: 2).form?.fields.first)
        XCTAssertTrue(remounted.resetsDraft(after: form.fields.first))
        XCTAssertFalse(remounted.resetsDraft(after: remounted))
        var launch = StoreGuestLaunchContext()
        launch.mode = .view
        XCTAssertFalse(form.allowsSecureInputs(for: launch))
        launch.isLocalTrialCommand = true
        XCTAssertTrue(form.allowsSecureInputs(for: launch))
        launch.invocation.type = .background
        XCTAssertFalse(form.allowsSecureInputs(for: launch))
        let edit = Session.Event.formEdit("p", value: .text("edited"))
        XCTAssertTrue(edit.allowed(in: frame))
        XCTAssertFalse(edit.allowed(in: try snapshot(change: false)))
        XCTAssertTrue(Session.Event.formFocus("p", value: .text("seed")).allowed(in: frame))
        XCTAssertFalse(Session.Event.formEdit("p", value: .text("edited"), blur: true).allowed(in: frame))
        XCTAssertFalse(Session.Event.formEdit("p", value: .toggle(true)).allowed(in: frame))
        XCTAssertFalse(try snapshot("text").form?.valid == true)
        XCTAssertFalse(try snapshot(seed: String(repeating: "中", count: 342)).form?.valid == true)
    }
    #endif

    func testOnlyCurrentTypedFormActionsCanDeliverValues() throws {
        let frame = try decode(fixture)
        XCTAssertTrue(frame.form?.valid == true)
        let values: [String: Session.FieldValue] = ["title": .text("中文"), "secret": .text("pass"), "pick": .text("2026-11-01")]
        XCTAssertTrue(Session.Event.formSubmit("save", values: values).allowed(in: frame))
        XCTAssertFalse(Session.Event.formSubmit("stale", values: values).allowed(in: frame))
        XCTAssertFalse(Session.Event.action("save").allowed(in: frame))
        XCTAssertFalse(Session.Event.action("pick").allowed(in: frame))
        XCTAssertFalse(Session.Event.formEdit("secret", value: .text("pass")).allowed(in: frame))
        XCTAssertFalse(Session.Event.formEdit("file", value: .tags(["invalid"])).allowed(in: frame))
        XCTAssertTrue(Session.Event.formEdit("title", value: .text("中文"), blur: true).allowed(in: frame))
        XCTAssertFalse(Session.Event.formEdit("title", value: .toggle(true)).allowed(in: frame))
        XCTAssertFalse(Session.Event.formSubmit("save", values: values.merging(["file": .tags(["invalid"])]) { _, new in new }).allowed(in: frame))
    }

    func testFocusRequiresAnObservedNonSecretFieldAndTypedValue() throws {
        let frame = try decode(fixture.replacingOccurrences(of: #""observesBlur":true"#,
                                                             with: #""observesBlur":true,"observesFocus":true,"focusRequest":2"#))
        XCTAssertTrue(frame.form?.valid == true)
        XCTAssertTrue(Session.Event.formFocus("title", value: .text("输入")).allowed(in: frame))
        XCTAssertFalse(Session.Event.formFocus("title", value: .toggle(true)).allowed(in: frame))
        XCTAssertFalse(Session.Event.formFocus("secret", value: .text("pass")).allowed(in: frame))
        XCTAssertFalse(Session.Event.formFocus("pick", value: .text("2026-11-04")).allowed(in: frame))
        XCTAssertFalse(Session.Event.formFocus("retired", value: .text("")).allowed(in: frame))
        XCTAssertFalse(try decode(fixture.replacingOccurrences(of: #""kind":"file""#, with: #""kind":"file","focusRequest":2"#)).form?.valid == true)
    }

    func testMarkdownWrapKeepsUnicodeSelectionAndInsertionPoint() throws {
        let emoji = try XCTUnwrap(MacOSReviewedMarkdownEditing.wrap("字🚀尾", selection: NSRange(location: 1, length: 2), style: .bold))
        XCTAssertEqual(emoji.text, "字**🚀**尾")
        XCTAssertEqual(emoji.selection, NSRange(location: 3, length: 2))
        let insertion = try XCTUnwrap(MacOSReviewedMarkdownEditing.wrap("中文", selection: NSRange(location: 1, length: 0), style: .italic))
        XCTAssertEqual(insertion.text, "中**文")
        XCTAssertEqual(insertion.selection.location, 2)
        XCTAssertNil(MacOSReviewedMarkdownEditing.wrap("🚀", selection: NSRange(location: 1, length: 1), style: .italic))
        XCTAssertNil(MacOSReviewedMarkdownEditing.wrap(String(repeating: "a", count: 4096), selection: NSRange(location: 0, length: 1), style: .italic))
    }

    func testDateOnlyBoundsAndValidGregorianDays() throws {
        let frame = try decode(fixture)
        XCTAssertTrue(Session.Event.pickDate("pick", value: "2026-11-01").allowed(in: frame))
        XCTAssertTrue(Session.Event.pickDate("pick", value: "2026-11-30").allowed(in: frame))
        for wrong in ["2026-10-31", "2026-11-31", "2026-11-05T00:00:00Z", "2026-11-1"] {
            XCTAssertFalse(Session.Event.pickDate("pick", value: wrong).allowed(in: frame))
        }
        let date = try XCTUnwrap(frame.actions.last?.date)
        let parsed = try XCTUnwrap(date.parse("2026-11-23"))
        XCTAssertEqual(date.string(parsed), "2026-11-23")
    }

    func testPasswordDraftIsolationOnReusedFieldID() throws {
        typealias Field = Session.FormSnapshot.Field
        func field(_ kind: String, reset: Int? = nil) throws -> Field {
            var properties: [String: Any] = ["id": "shared", "kind": kind, "observesChange": false, "observesBlur": false]
            properties["resetRequest"] = reset
            return try JSONDecoder().decode(Field.self, from: JSONSerialization.data(withJSONObject: properties))
        }

        let secure = try field("password")
        let reset = try field("password", reset: 1)
        for kind in ["text", "checkbox", "area", "tags"] {
            let plain = try field(kind)
            XCTAssertTrue(secure.resetsDraft(after: plain))
            XCTAssertTrue(plain.resetsDraft(after: secure))
            XCTAssertFalse(plain.resetsDraft(after: plain))
        }
        XCTAssertEqual(secure.initial, .text(""))
        XCTAssertFalse(secure.resetsDraft(after: secure))
        XCTAssertTrue(reset.resetsDraft(after: secure))
        XCTAssertFalse(reset.resetsDraft(after: reset))
        XCTAssertTrue(reset.resetsDraft(after: nil))
    }

    func testPasswordOnlyAllowsExplicitSubmissionWithinUTF8Limit() throws {
        let frame = try decode(fixture)
        let field = try XCTUnwrap(frame.form?.fields.first { $0.id == "secret" })
        func allowed(_ value: Session.FieldValue) -> Bool {
            Session.Event.formSubmit("save", values: [
                "title": .text(""), "secret": value, "pick": .text("2026-11-01")
            ]).allowed(in: frame)
        }
        guard case .text("") = field.initial else { return XCTFail("Expected empty initial field") }
        XCTAssertTrue(allowed(field.initial))
        let boundary = String(repeating: "🔒", count: 256)
        XCTAssertTrue(allowed(.text(boundary)))
        XCTAssertFalse(allowed(.text(boundary + "a")))
        XCTAssertFalse(allowed(.toggle(false)))
        XCTAssertFalse(Session.Event.formEdit("secret", value: .text(boundary), blur: true).allowed(in: frame))
    }

    func testPasswordValueIsNotAcceptedFromGuestSnapshot() throws {
        let invalid = fixture.replacingOccurrences(of: #""kind":"password""#, with: #""kind":"password","value":"should-never-return""#)
        XCTAssertFalse(try decode(invalid).form?.valid == true)
    }
}

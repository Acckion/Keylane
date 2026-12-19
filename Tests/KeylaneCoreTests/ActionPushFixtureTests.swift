import Foundation
import XCTest
import os
@testable import KeylaneCore

final class ActionPushFixtureTests: XCTestCase {
    func testDriverSessionRoutesActualPushBackAndCallbacks() throws {
        let env=ProcessInfo.processInfo.environment
        guard let path=env["ACTION_PUSH_BUNDLE"],let helper=env["ACTION_PUSH_HELPER"] else {throw XCTSkip("synthetic push fixture required")}
        let source=try String(contentsOfFile:path,encoding:.utf8),mailbox=MacOSReviewedViewSession.Mailbox()
        let frames=OSAllocatedUnfairLock(initialState:[MacOSReviewedViewSession.Detail]())
        try MacOSReviewedViewSession.run(helper:URL(fileURLWithPath:helper),source:source,process:MacOSOwnedHelperProcess(),timeout:.seconds(8),capabilities:["view.render"],mailbox:mailbox,isCurrent:{true},publish:{detail,revision in
            frames.withLock { $0.append(detail) }
            let selection: MacOSReviewedViewSession.Mailbox.Selection
            switch revision {
            case 0,2:
                let action=try XCTUnwrap(detail.actions.first);let event=MacOSReviewedViewSession.Event.action(action.id)
                XCTAssertTrue(event.allowed(in:detail));XCTAssertFalse(MacOSReviewedViewSession.Event.action("unknown").allowed(in:detail));selection = .action(event)
            case 1,3,4: selection = .action(.back)
            case 5: selection = .finish
            default: XCTFail("unexpected frame");selection = .finish
            }
            XCTAssertTrue(mailbox.submit(selection,revision:revision))
        })
        let got=frames.withLock{$0}
        XCTAssertEqual(got.map(\.markdown),["root:","child","root:push,pop","child","root:push,pop,push,pop","root:push,pop,push,pop"])
        XCTAssertEqual(got.map(\.depth),[0,1,0,1,0,0]);XCTAssertEqual(got[0].pageID,got[2].pageID);XCTAssertNotEqual(got[1].pageID,got[3].pageID)
        XCTAssertEqual(got[0].actions.first?.icon?.source,"star-16");XCTAssertEqual(got[0].actions.first?.style,.destructive);XCTAssertEqual(got[0].actions.first?.shortcut?.key,"p")
        XCTAssertEqual(got[0].actions.first?.shortcut?.modifiers,["cmd","shift"])
        XCTAssertTrue(got.allSatisfy { ($0.effects ?? []).isEmpty && ($0.dataRequests ?? []).isEmpty })
    }
    func testActionSectionTitleIsOptionalAndBounded() throws {
        for (title, valid) in [(nil, true), ("Repeated", true), (String(repeating: "界", count: 86), false)] as [(String?, Bool)] {
            var raw: [String: Any] = ["id": "a", "title": "Action", "style": "regular", "group": 1]
            raw["sectionTitle"] = title
            let action = try JSONDecoder().decode(MacOSReviewedViewSession.Detail.Action.self, from: JSONSerialization.data(withJSONObject: raw))
            var ids = Set<String>()
            XCTAssertEqual(action.collectIDs(&ids), valid)
        }
    }

    func testInvalidForgedIconIsRejected() throws {
        let invalid = #"{"id":"a","title":"bad","style":"regular","icon":{"source":""}}"#
        let action=try JSONDecoder().decode(MacOSReviewedViewSession.Detail.Action.self,from:Data(invalid.utf8))
        var ids=Set<String>(); XCTAssertFalse(action.collectIDs(&ids))
    }
}

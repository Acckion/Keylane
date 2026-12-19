import Foundation
import XCTest
@testable import KeylaneCore

final class MacOSNodeTimersTests: XCTestCase {
    func testStageRequiresAnExistingReviewedGrant() {
        var reviewed = MacOSReviewedCustomDice.entry
        XCTAssertTrue(reviewed.capabilities.contains(MacOSNoViewCapabilities.timers))
        XCTAssertEqual(MacOSNodeTimers.stagedFiles(for: [reviewed]).map(\.path), [
            MacOSNodeTimers.root + "/index.js", MacOSNodeTimers.root + "/promises.js"
        ])
        XCTAssertTrue(MacOSNodeTimers.stagedFiles(for: []).isEmpty)
        XCTAssertTrue(MacOSNodeTimers.stagedFiles(for: MacOSReviewedUnixTimestamp.entries).isEmpty)
        reviewed.mode = .view
        XCTAssertEqual(MacOSNodeTimers.stagedFiles(for: [reviewed]).count, 2)
        var withoutGrant = MacOSReviewedUnixTimestamp.entries[0]
        withoutGrant.mode = .view
        XCTAssertTrue(MacOSNodeTimers.stagedFiles(for: [withoutGrant]).isEmpty)
    }
    func testLegacyPlanEncodingAndTimerViewBounds() throws {
        struct LegacyPlan: Encodable { let files: [MacOSExtensionBuild.File]; let entries: [String]; let viewEntries: [String]? }
        let raw = [MacOSExtensionBuild.File(path: "package.json", body: Data("{}".utf8)), .init(path:"src/a.js",body:Data("export default 1".utf8)), .init(path:MacOSExtensionBuild.viewAPIAdapterPath,body:Data()), .init(path:MacOSExtensionBuild.viewUtilsAdapterPath,body:Data()), .init(path:MacOSExtensionBuild.reactViewRuntimeModule,body:Data())]
        for views: [String]? in [nil,["src/a.js"]] {
            let plan = try MacOSExtensionBuild.Plan(files:raw,entries:["src/a.js"],viewEntries:views)
            let old = LegacyPlan(files:plan.files,entries:plan.entries,viewEntries:views)
            let oldBytes = try MacOSExtensionBuild.encode(old), newBytes = try MacOSExtensionBuild.encode(plan)
            XCTAssertEqual(oldBytes,newBytes); XCTAssertEqual(try plan.digest,MacOSExtensionBuild.hash(oldBytes))
            let restored = try JSONDecoder().decode(MacOSExtensionBuild.Plan.self,from:oldBytes)
            XCTAssertNil(restored.timerViewEntries); XCTAssertEqual(try restored.digest,try plan.digest)
            XCTAssertThrowsError(try MacOSExtensionBuild.Plan(files:raw,entries:["src/a.js"],viewEntries:views,timerViewEntries:["src/a.js"]))
        }
        let withTimers = raw + MacOSNodeTimers.files
        XCTAssertThrowsError(try MacOSExtensionBuild.Plan(files:withTimers,entries:["src/a.js"],viewEntries:["src/a.js"],timerViewEntries:["src/missing.js"]))
        let allowed = try MacOSExtensionBuild.Plan(files:withTimers,entries:["src/a.js"],viewEntries:["src/a.js"],timerViewEntries:["src/a.js"])
        XCTAssertEqual(allowed.timerViewEntries,["src/a.js"])
    }
}

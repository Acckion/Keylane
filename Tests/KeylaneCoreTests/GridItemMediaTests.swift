import Foundation
import XCTest
import os
@testable import KeylaneCore

final class GridItemMediaTests: XCTestCase {
    func testOnlyAuthoredGridTitleParticipatesInSearch() throws {
        let value = """
        {"grid":{"columns":2,"inset":"md","fit":"contain","aspectRatio":1},
         "sections":[{"rows":[
            {"id":"a","title":"fallback-id","subtitle":"From a"},
            {"id":"b","title":"Title","gridTitle":"Title","subtitle":"From b"}
         ]}],"filtering":true,"observesQuery":false,"showsDetail":false,"hasMore":false}
        """
        let list = try JSONDecoder().decode(MacOSReviewedViewSession.ListSnapshot.self, from: Data(value.utf8))
        XCTAssertTrue(list.valid)
        XCTAssertEqual(list.matchingSections("fallback-id").flatMap(\.rows).map(\.id), [])
        XCTAssertEqual(list.matchingSections("from a").flatMap(\.rows).map(\.id), ["a"])
        XCTAssertEqual(list.matchingSections("Title").flatMap(\.rows).map(\.id), ["b"])
    }

    func testGridArtworkOnlyResolvesPackagedBytesWithLiveGrant() async throws {
        let lease = OSAllocatedUnfairLock(initialState: true)
        let light = Data([1, 2, 3]), dark = Data([4, 5, 6])
        var launch = StoreGuestLaunchContext()
        launch.mode = .view
        launch.packagedAssets = ["/assets/light.png": light, "/assets/dark.png": dark]
        let installation = StoreRuntimeBridge.Installation(id: UUID().uuidString, generation: 1)
        let receipt = StoreRuntimeBridge.Receipt(provenance: .init(installation: installation,
            entry: "src/grid.js", projectDigest: String(repeating: "a", count: 64),
            runtimeDigest: String(repeating: "b", count: 64)), artifactDigest: String(repeating: "c", count: 64))
        func access(_ grants: Set<String>) throws -> MacOSReviewedViewSession.ArtworkAccess {
            let ticket = StoreGuestRunTicket(id: UUID(), profileID: UUID(), installation: installation,
                receipt: receipt, commandID: "synthetic", capabilities: grants, launchContext: launch,
                macOSLease: lease, liveLease: { lease.withLock { $0 } })
            XCTAssertTrue(ticket.consumeForStart())
            return .init(ticket: ticket, network: nil)
        }
        let allowed = try access(["view.render", MacOSReviewedRaycastAssets.capability])
        let assetDenied = try access(["view.render"])
        let lightBytes = await allowed.image("/assets/light.png")
        let darkBytes = await allowed.image("dark.png")
        let denied = await assetDenied.image("/assets/light.png")
        let outside = await allowed.image("/outside/mock.png")
        XCTAssertEqual(lightBytes, light)
        XCTAssertEqual(darkBytes, dark)
        XCTAssertNil(denied)
        XCTAssertNil(outside)
        lease.withLock { $0 = false }
        let revoked = await allowed.image("/assets/light.png")
        XCTAssertNil(revoked)
    }

    func testMediaMetadataUsesExistingLengthLimits() throws {
        typealias Row = MacOSReviewedViewSession.ListSnapshot.Row
        func decode(_ fields: [String: Any]) throws -> Row {
            var raw: [String: Any] = ["id": "row", "title": "Fallback"]
            raw.merge(fields) { _, new in new }
            return try JSONDecoder().decode(Row.self, from: JSONSerialization.data(withJSONObject: raw))
        }
        let row = try decode(["darkColor": "#ffffff", "gridTooltip": "Info",
                              "icon": ["source": "star-16", "tintColor": "#ffff", "darkTintColor": "#12345678"]])
        XCTAssertTrue(row.valid)
        XCTAssertEqual(row.icon?.darkTintColor, "#12345678")
        XCTAssertNil(row.gridTitle)
        XCTAssertFalse(try decode(["gridTooltip": String(repeating: "x", count: 257)]).valid)
        XCTAssertTrue(try decode(["color": "oklch(0.56947 0.178234 182.3001 / 62.3%)"]).valid)
        XCTAssertFalse(try decode(["darkColor": String(repeating: "x", count: 65)]).valid)
        XCTAssertFalse(try decode(["icon": ["source": "star-16", "darkTintColor": String(repeating: "x", count: 65)]]).valid)
    }
}

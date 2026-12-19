import XCTest
@testable import KeylaneCore

final class RaycastStorePrereleasePlanTests: XCTestCase {
    private func plan(_ root: [String: Any], _ nodes: [String: [String: Any]]) throws -> RaycastStoreDependencyPlan {
        var packages: [String: Any] = ["": root]
        for (name, node) in nodes { packages["node_modules/" + name] = node }
        let data = try JSONSerialization.data(withJSONObject: ["lockfileVersion": 3, "packages": packages])
        return try RaycastStoreDependencyPlan(lockJSON: data)
    }

    func testOnlyUnreachableDevOrOptionalStrictPrereleasesAreAccepted() throws {
        XCTAssertNoThrow(try plan([:], ["x": ["version": "1.2.3-beta.2", "dev": true]]))
        XCTAssertNoThrow(try plan([:], ["x": ["version": "1.2.3-rc.1", "optional": true]]))
        let bad = ["1.2.3-rc.01", "1.2.3-rc..1", "1.2.3-beta\n", "1.2.3-beta+build"]
        for version in bad {
            XCTAssertThrowsError(try plan([:], ["x": ["version": version, "dev": true]])) {
                XCTAssertEqual($0 as? RaycastStoreDependencyPlan.Failure, .invalidVersion("node_modules/x"))
            }
        }
        XCTAssertThrowsError(try plan([:], ["x": ["version": "1.2.3-beta"]])) {
            XCTAssertEqual($0 as? RaycastStoreDependencyPlan.Failure, .invalidVersion("node_modules/x"))
        }
        XCTAssertThrowsError(try plan([:], ["x": ["version": "1.2.3-beta", "dev": true, "integrity": "sha512-bad"]])) {
            XCTAssertEqual($0 as? RaycastStoreDependencyPlan.Failure, .invalidIntegrity("node_modules/x"))
        }
    }

    func testReachablePrereleaseRejectedDespiteMisleadingFlags() throws {
        let prerelease: [String: Any] = ["version": "1.2.3-beta.2", "dev": true]
        let cases: [([String: Any], [String: [String: Any]])] = [
            (["dependencies": ["x": "*"]], ["x": prerelease]),
            (["dependencies": ["a": "*"]], ["a": ["version": "1.0.0", "dependencies": ["x": "*"]], "x": prerelease]),
            (["optionalDependencies": ["x": "*"]], ["x": ["version": "1.2.3-rc.1", "optional": true]])
        ]
        for (root, nodes) in cases {
            XCTAssertThrowsError(try plan(root, nodes)) {
                XCTAssertEqual($0 as? RaycastStoreDependencyPlan.Failure, .invalidVersion("node_modules/x"))
            }
        }
    }
}

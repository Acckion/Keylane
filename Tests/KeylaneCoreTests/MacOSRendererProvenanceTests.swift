import Foundation
import XCTest
@testable import KeylaneCore

final class MacOSRendererProvenanceTests: XCTestCase {
    private let entry = "src/probe.tsx"
    private func files() -> [MacOSExtensionBuild.File] {
        [ .init(path:"package.json",body:Data(#"{"name":"fixture"}"#.utf8)),
          .init(path:"src/probe.tsx",body:Data("export default 1".utf8)),
          .init(path:"node_modules/react/package.json",body:Data(#"{"name":"react","version":"19.3.1"}"#.utf8)),
          .init(path:"node_modules/react-reconciler/package.json",body:Data(#"{"name":"react-reconciler","version":"0.33.0"}"#.utf8)),
          .init(path:"node_modules/scheduler/package.json",body:Data(#"{"name":"scheduler","version":"0.27.0"}"#.utf8)) ]
    }
    func testPlanDigestCanonicalAndSensitiveToEachRendererComponent() throws {
        let original = files()
        let plan = try MacOSExtensionBuild.Plan(files:original,entries:[entry])
        let reordered = try MacOSExtensionBuild.Plan(files:original.reversed(),entries:[entry])
        XCTAssertEqual(try plan.digest,try reordered.digest)
        for name in ["react", "react-reconciler", "scheduler"] {
            let changed = original.map { f in
                f.path == "node_modules/\(name)/package.json" ? MacOSExtensionBuild.File(path:f.path,body:Data(#"{"name":"different"}"#.utf8)) : f
            }
            let modified = try MacOSExtensionBuild.Plan(files:changed,entries:[entry])
            XCTAssertNotEqual(try plan.digest,try modified.digest)
        }
    }
    func testArtifactRejectsReplyForDifferentPlan() throws {
        let plan = try MacOSExtensionBuild.Plan(files:files(),entries:[entry])
        let recipe = try MacOSExtensionBuild.Recipe(compilerSHA256:String(repeating:"a",count:64),helperSHA256:String(repeating:"b",count:64))
        let request = try MacOSExtensionBuild.Request(recipe:recipe,plan:plan)
        let outputs = [MacOSExtensionBuild.File(path:entry,body:Data("compiled".utf8))]
        let good = MacOSExtensionBuild.Reply(id:request.id,recipeDigest:try recipe.digest,projectDigest:try plan.digest,commands:outputs)
        XCTAssertEqual(try MacOSExtensionBuild.Artifact(request:request,reply:good).inventory.projectDigest,try plan.digest)
        let bad = MacOSExtensionBuild.Reply(id:request.id,recipeDigest:try recipe.digest,projectDigest:String(repeating:"0",count:64),commands:outputs)
        XCTAssertThrowsError(try MacOSExtensionBuild.Artifact(request:request,reply:bad)) {
            XCTAssertEqual($0 as? MacOSExtensionBuild.Failure,.response)
        }
    }
}

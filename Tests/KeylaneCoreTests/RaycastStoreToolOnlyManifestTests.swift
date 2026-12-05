import Foundation
import XCTest
@testable import KeylaneCore

final class RaycastStoreToolOnlyManifestTests: XCTestCase {
    private func manifest(_ suffix: String) -> Data {
        Data((#"{"name":"fixture-only","author":"fixture","title":"Only tools","platforms":["macOS"]"# + suffix + "}").utf8)
    }

    func testToolOnlyMetadataNeedsExplicitHostPathAndValidTools() throws {
        let tools = #","tools":[{"name":"greet","title":"Greeting","description":"Fixture"}]"#
        for bytes in [manifest(tools), manifest(tools + #","commands":[]"#)] {
            XCTAssertThrowsError(try RaycastStoreSourcePackage.installableMetadata(bytes))
            XCTAssertTrue(try RaycastStoreSourcePackage.installableMetadata(bytes, allowsToolOnly: true).commands.isEmpty)
            XCTAssertThrowsError(try RaycastExtensionManifest.readStoreManifest(bytes, files: ["src/greet.ts"]))
            let parsed = try RaycastExtensionManifest.readStoreManifest(bytes, files: ["src/greet.ts"], allowsToolOnly: true)
            XCTAssertThrowsError(try parsed.selectingStoreEntries([]))
            XCTAssertTrue(try parsed.selectingStoreEntries([], allowsToolOnly: true).commands.isEmpty)
        }
        for bytes in [manifest(""), manifest(#","tools":[]"#), manifest(tools + #","commands":null"#)] {
            XCTAssertThrowsError(try RaycastStoreSourcePackage.installableMetadata(bytes, allowsToolOnly: true))
        }
    }

    func testToolOnlyExceptionCannotMaskADeclaredLauncherCommand() throws {
        let manifest = manifest(#","commands":[{"name":"launch","title":"Launch","mode":"no-view"}]"#)
        let parsed = try RaycastExtensionManifest.readStoreManifest(manifest, files: ["src/launch.ts"], allowsToolOnly: true)
        XCTAssertThrowsError(try parsed.selectingStoreEntries([], allowsToolOnly: true))
        XCTAssertEqual(try parsed.selectingStoreEntries(["src/launch.ts"], allowsToolOnly: true).commands.count, 1)
    }
}

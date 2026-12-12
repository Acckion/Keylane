import Foundation
import XCTest
@testable import KeylaneCore

final class MacOSReviewedRaycastAssetModuleTests: XCTestCase {
    func testPackagedVirtualFileModulesCanBeStaged() throws {
        let files = MacOSReviewedRaycastAssets.files
        XCTAssertEqual(files.map(\.path), [
            "node_modules/@keylane/reviewed-assets/index.js",
            "node_modules/@keylane/reviewed-assets/promises.js"
        ])
        let source = try XCTUnwrap(String(data: files[0].body, encoding: .utf8))
        XCTAssertTrue(source.contains("O_NOFOLLOW:256"))
        XCTAssertTrue(source.contains("if (callback === undefined) return asyncReadFile"))
        XCTAssertTrue(source.contains("export function createReadStream"))
        XCTAssertTrue(source.contains("options.fd != null"))
        XCTAssertTrue(source.contains("snapshot = readFileSync(path)"))
        XCTAssertTrue(source.contains("Buffer.isEncoding(encoding)"))
        guard let path = ProcessInfo.processInfo.environment["KEYLANE_VIRTUAL_ASSET_MODULE_STAGE"] else { return }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        for file in files {
            let destination = root.appendingPathComponent(file.path)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.body.write(to: destination, options: .withoutOverwriting)
        }
    }
}

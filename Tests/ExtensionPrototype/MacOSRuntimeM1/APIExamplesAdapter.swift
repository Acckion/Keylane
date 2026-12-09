import Foundation
@testable import KeylaneCore

// Offline staging only. This fixture never modifies the command review list.
@main struct APIExamplesAdapter {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let output = root.appendingPathComponent("view")
        let plain = root.appendingPathComponent("no-view")
        for (folder, files) in [(output, MacOSReviewedRaycastViewAdapter.files),
                                (plain, MacOSReviewedRaycastAPI.files)] {
            for file in files {
                let destination = folder.appendingPathComponent(file.path)
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try file.body.write(to: destination, options: .withoutOverwriting)
            }
        }
        for name in CommandLine.arguments.dropFirst(2) {
            try MacOSReviewedRaycastViewAdapter.wrapper(command: "src/" + name + ".tsx")
                .write(to: output.appendingPathComponent(name + "-entry.mjs"), options: .withoutOverwriting)
        }
    }
}

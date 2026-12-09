import Foundation
import KeylaneCore

let base = URL(fileURLWithPath: ProcessInfo.processInfo.environment["KEYLANE_FILE_TEST_ROOT"]!)
let scope = base.appendingPathComponent("scope")
let database = base.appendingPathComponent("index/index.sqlite")
let store = try FileSearchIndex(url: database)
let initial = store.beginFilenameBulkWrite()
precondition(initial != nil)
precondition(store.beginFilenameBulkWrite() == nil, "The scoped threshold must not nest")
func insert(_ index: Int) throws {
    let name = "filename-probe-\(index).dat"
    let file = scope.appendingPathComponent(name)
    try store.stageMetadata(.init(path: file.path, name: name, volume: "/", modified: 1,
                                  directory: false, symlink: false),
                            root: scope.path, epoch: "n:bulk", contentSearch: false)
}
enum FixtureError: Error { case cancelled }
do {
    defer { store.endFilenameBulkWrite(restoring: initial!) }
    try store.transaction {
        try insert(0)
        throw FixtureError.cancelled
    }
    preconditionFailure("Expected cancellation")
} catch FixtureError.cancelled {}
precondition(try! store.stats().entries == 0, "Bulk checkpoint mode must not change rollback")
let restored = store.beginFilenameBulkWrite()
precondition(restored == initial, "Cancellation must restore the prior automatic threshold")
try store.transaction { for index in 0..<128 { try insert(index) } }
store.endFilenameBulkWrite(restoring: restored!)
let reopened = try FileSearchIndex(url: database)
var options = FileSearchOptions(roots: [scope.path]); options.ignorePatterns = []
precondition(try! reopened.stats().entries == 128)
precondition(try! reopened.search("filename-probe", options: options).count == 128)
precondition(reopened.beginFilenameBulkWrite() == initial, "The threshold must not be persistent")
print("PASS filename bulk checkpointing preserves rollback, restores the old policy and reopens with intact results")

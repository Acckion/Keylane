import AppKit
import KeylaneCore
import SQLite3

setbuf(stdout, nil)
let base = URL(fileURLWithPath: ProcessInfo.processInfo.environment["KEYLANE_FILE_TEST_ROOT"]!).appendingPathComponent("content")
let scope = base.appendingPathComponent("scope")
let store = base.appendingPathComponent("index")
try FileManager.default.createDirectory(at: scope, withIntermediateDirectories: true)
let file = scope.appendingPathComponent("document.txt")
try Data("initialbody".utf8).write(to: file)
let suite = "org.keylane.content-test." + UUID().uuidString
let prefs = UserDefaults(suiteName: suite)!
defer { prefs.removePersistentDomain(forName: suite) }
var options = FileSearchOptions(roots: [scope.path]); options.contentSearch = true; options.ignorePatterns = []
prefs.set(try JSONEncoder().encode(options), forKey: "fileSearchOptions")
prefs.set(options.roots, forKey: "fileSearchSelectedScopes")
let db = try FileSearchIndex(url: store.appendingPathComponent("index.sqlite"))
func stage() throws {
    let date = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as! Date
    try db.stageMetadata(.init(path: file.path, name: file.lastPathComponent, volume: "/", modified: date.timeIntervalSince1970,
                               directory: false, symlink: false), root: scope.path, epoch: "c:test", contentSearch: true, force: true)
}
try stage()
let first = try db.nextContentJob()!
try Data("freshbody".utf8).write(to: file, options: .atomic)
try stage()
precondition(try! !db.completeContent(first, body: "obsoletebody"))
let fresh = try db.nextContentJob()!
let text = try FileContentReader.read(fresh)
precondition(text == "freshbody")
func databaseSQL(_ sql: String) {
    var connection: OpaquePointer?
    precondition(sqlite3_open(store.appendingPathComponent("index.sqlite").path, &connection) == SQLITE_OK)
    defer { sqlite3_close(connection) }
    precondition(sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK)
}
databaseSQL("CREATE TRIGGER reject_body BEFORE UPDATE OF body ON files WHEN new.body<>'' BEGIN SELECT RAISE(ABORT,'fixture'); END")
do {
    _ = try db.completeContent(fresh, body: text)
    preconditionFailure("Body commit must fail")
} catch {}
let retained = try db.nextContentJob()!
precondition(retained.token == fresh.token && retained.revision == fresh.revision)
precondition(try! db.search("document", options: options).count == 1)
databaseSQL("DROP TRIGGER reject_body")
let reopened = try FileSearchIndex(url: store.appendingPathComponent("index.sqlite"))
precondition(try! reopened.completeContent(fresh, body: text))
precondition(try! reopened.search("freshbody", options: options).count == 1)
print("PASS explicit body jobs reject stale work, roll back failures and recover on reopen")

// An existing body in the same database must never become a fallback.
let controller = FileSearchController(directory: store, preferences: prefs, watchChanges: false, startImmediately: false)
controller.setIndexPaused(true)
controller.testSpotlight = { _, _, reply in reply([]) }
var results: [SpotlightFile] = []
controller.updated = { rows, _ in results = rows }
controller.startRuntime()
func check(_ query: String, _ expected: [String]) {
    controller.search(query)
    let deadline = Date().addingTimeInterval(10)
    while (controller.isSearching || controller.lastPublishedQuery != query) && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    precondition(!controller.isSearching && controller.lastPublishedQuery == query && results.map(\.id) == expected)
}
check("document", [file.path])
check("freshbody", [])
controller.testSpotlight = { _, _, reply in reply([file.path]) }
check("systemonly", [file.path])
controller.stopRuntime()
prefs.set([scope.path: Data([0])], forKey: "fileSearchGrants")
let denied = FileSearchController(directory: store, preferences: prefs, watchChanges: false)
denied.testSpotlight = { _, _, reply in reply([file.path]) }
denied.updated = { rows, _ in precondition(!rows.contains { $0.matchesContent }) }
denied.search("systemonly")
let deadline = Date().addingTimeInterval(10)
while denied.isSearching && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
precondition(!denied.isSearching)
denied.stopRuntime()
print("PASS old bodies stay invisible and an unresolved grant cannot publish system body hits")

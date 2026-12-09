import AppKit
import KeylaneCore

setbuf(stdout, nil)
let base = URL(fileURLWithPath: ProcessInfo.processInfo.environment["KEYLANE_FILE_TEST_ROOT"]!).appendingPathComponent("search")
let scope = base.appendingPathComponent("scope")
try FileManager.default.createDirectory(at: scope, withIntermediateDirectories: true)
let file = scope.appendingPathComponent("match-first.txt")
try Data().write(to: file)
let suite = "org.keylane.search-scheduling." + UUID().uuidString
let prefs = UserDefaults(suiteName: suite)!
defer { prefs.removePersistentDomain(forName: suite) }
var options = FileSearchOptions(roots: [scope.path]); options.ignorePatterns = []; options.contentSearch = true
prefs.set(try JSONEncoder().encode(options), forKey: "fileSearchOptions")
prefs.set(options.roots, forKey: "fileSearchSelectedScopes")
let store = base.appendingPathComponent("index")
let controller = FileSearchController(directory: store, preferences: prefs, watchChanges: false)
controller.testSpotlight = { _, _, reply in reply([]) }
var results: [SpotlightFile] = []
controller.updated = { rows, _ in results = rows }
func pump(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
func wait(_ label: String, _ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(35)
    while !condition(), Date() < deadline { pump(0.01) }
    precondition(condition(), label + ": " + controller.indexStatus)
}
controller.search("match-first")
wait("Fixture indexed") { !controller.indexing && !controller.isSearching && results.count == 1 }
let firstGate = DispatchSemaphore(value: 0), secondGate = DispatchSemaphore(value: 0)
let lock = NSLock(); var calls = 0
controller.testBeforeLocalQuery = { _ in
    lock.lock(); calls += 1; let call = calls; lock.unlock()
    if call == 1 { firstGate.wait() }
    if call == 2 { secondGate.wait() }
}
func count() -> Int { lock.lock(); defer { lock.unlock() }; return calls }
let before = controller.testQueryDiagnostics
controller.search("match")
wait("First local query active") { count() == 1 }
for _ in 0..<100 { controller.testRefreshQuery(); pump(0.002) }
precondition(controller.testQueryDiagnostics.pending == 1)
firstGate.signal()
wait("Same-query result is usable while fresher query waits") {
    count() == 2 && controller.lastPublishedQuery == "match" && !controller.isSearching && results.count == 1
}
let latest = scope.appendingPathComponent("match-latest.txt")
try Data().write(to: latest)
let db = try FileSearchIndex(url: store.appendingPathComponent("index.sqlite"))
try db.put(.init(path: latest.path, name: latest.lastPathComponent, volume: "/", modified: 1, directory: false, symlink: false), root: scope.path, epoch: "n:fixture")
secondGate.signal()
wait("Latest queued refresh sees new records") { results.count == 2 && !controller.isSearching }
let after = controller.testQueryDiagnostics
precondition(after.executed - before.executed == 2, "Superseded refreshes executed on the reader")
print("PASS 100 refreshes keep one pending request; current result publishes before the latest refresh completes")
let stable = controller.testQueryDiagnostics.submitted
for _ in 0..<1000 { controller.search("match") }
pump(0.1)
precondition(controller.testQueryDiagnostics.submitted == stable, "Identical public search repeated SQL")
print("PASS 1000 duplicate search calls perform no extra SQL")
// A covered result list can outlive its visible window on another Space.
controller.setQueryResultsVisible(false)
let hiddenCount = controller.testQueryDiagnostics.submitted
let replacement = scope.appendingPathComponent("match-replacement.txt")
try Data().write(to: replacement)
try db.removeUnseenEntry(root: scope.path, path: latest.path, epoch: "removed")
try db.put(.init(path: replacement.path, name: replacement.lastPathComponent, volume: "/", modified: 2, directory: false, symlink: false), root: scope.path, epoch: "new")
for _ in 0..<100 { controller.testRefreshQuery() }
pump(0.1)
precondition(controller.testQueryDiagnostics.submitted == hiddenCount)
controller.setQueryResultsVisible(true)
controller.setQueryResultsVisible(true)
wait("One refresh includes additions and removals") {
    Set(results.map(\.name)) == ["match-first.txt", "match-replacement.txt"]
}
precondition(controller.testQueryDiagnostics.submitted == hiddenCount + 1)
controller.setQueryResultsVisible(false)
controller.testRefreshQuery()
controller.cancel()
controller.setQueryResultsVisible(true)
pump(0.1)
precondition(controller.testQueryDiagnostics.submitted == hiddenCount + 1)
try db.put(.init(path: latest.path, name: latest.lastPathComponent, volume: "/", modified: 1, directory: false, symlink: false), root: scope.path, epoch: "restored")
print("PASS covered launcher submits zero index-triggered queries, resumes once, and drops cancelled refreshes")
// A changed query must revoke the blocked old result, unlike a data-only refresh.
let obsoleteGate = DispatchSemaphore(value: 0)
var entered = false
controller.testBeforeLocalQuery = { query in
    if query == "match-first" { lock.lock(); entered = true; lock.unlock(); obsoleteGate.wait() }
}
controller.search("match-first", standalone: false)
wait("Root query active") { lock.lock(); defer { lock.unlock() }; return entered }
let beforeBackspace = controller.testQueryDiagnostics.submitted
controller.search("ma", standalone: false)
obsoleteGate.signal()
pump(0.2)
precondition(!controller.isSearching && controller.lastPublishedQuery.isEmpty)
precondition(controller.testQueryDiagnostics.submitted == beforeBackspace)
controller.search("ma")
wait("Standalone short filename") { controller.lastPublishedQuery == "ma" && !results.isEmpty }
print("PASS root backspace cancels work while standalone short names remain searchable")
entered = false
controller.search("match-first")
wait("Obsolete query active") { lock.lock(); defer { lock.unlock() }; return entered }
controller.search("match-latest")
pump(0.1)
obsoleteGate.signal()
wait("New input wins") { controller.lastPublishedQuery == "match-latest" && results.map(\.name) == ["match-latest.txt"] && !controller.isSearching }
print("PASS changed input cancels obsolete work and never publishes the old query")
controller.search("match-latest", standalone: false)
wait("Root A settles") { !controller.isSearching && controller.lastPublishedQuery == "match-latest" }
var repeatedRoot = 0
controller.updated = { rows, _ in
    results = rows
    if controller.lastPublishedQuery == "match-latest" && !controller.isSearching { repeatedRoot += 1 }
}
var completeRoot: (([String]) -> Void)?
controller.testSpotlight = { _, _, reply in completeRoot = reply }
controller.search("match-other", standalone: false)
controller.search("match-latest", standalone: false)
wait("Second A publishes its preview while Spotlight is pending") {
    controller.isSearching && completeRoot != nil && controller.lastPublishedQuery == "match-latest" && results.map(\.name) == ["match-latest.txt"]
}
precondition(repeatedRoot == 0)
completeRoot?([])
wait("Second A republishes identical files") { repeatedRoot == 1 && results.map(\.name) == ["match-latest.txt"] }
controller.updated = { rows, _ in results = rows }
controller.testSpotlight = { _, _, reply in reply([]) }
print("PASS root A-B-A republishes identical files with completion")
// Start with the real page empty, then delete and retype the same Chinese term.
for (name, body) in [("进程说明.txt", ""), ("notes.txt", "后台进程")] {
    let url = scope.appendingPathComponent(name)
    try Data(body.utf8).write(to: url)
    try db.put(.init(path: url.path, name: name, volume: "/", modified: 1, directory: false, symlink: false),
               body: body, root: scope.path, epoch: "fixture")
}
var timings: [(Int, Int, Int, Int)] = []
controller.testQueryCompleted = { timings.append(($0, $1, $2, $3)) }
for attempt in 0..<2 {
    controller.search("")
    var finish: (([String]) -> Void)?
    controller.testSpotlight = { _, _, reply in finish = reply }
    controller.search("进程")
    wait("Name visible before body scan completes") {
        controller.lastPublishedQuery == "进程" && controller.isSearching && results.map(\.name) == ["进程说明.txt"]
    }
    precondition(timings.count == attempt)
    pump(0.05)
    finish?([scope.appendingPathComponent("notes.txt").path])
    wait("Body results included") { !controller.isSearching && results.map(\.name) == ["进程说明.txt", "notes.txt"] }
    precondition(timings.count == attempt + 1)
    let (first, database, total, count) = timings[attempt]
    precondition(first >= 0 && database >= 0 && total >= first + 40 && count == 2)
}
controller.testQueryCompleted = nil
print("PASS short Chinese name appears before content search; deletion and retyping preserve final hits")
// Resume the same short query against a changed body index.
controller.setQueryResultsVisible(false)
let beforeBodyChange = controller.testQueryDiagnostics.submitted
let bodyOnly = scope.appendingPathComponent("another-note.txt")
try Data("进程".utf8).write(to: bodyOnly)
try db.put(.init(path: bodyOnly.path, name: bodyOnly.lastPathComponent, volume: "/", modified: 2, directory: false, symlink: false),
           body: "进程", root: scope.path, epoch: "covered")
controller.testRefreshQuery()
controller.testRefreshQuery()
precondition(controller.testQueryDiagnostics.submitted == beforeBodyChange)
controller.testSpotlight = { _, _, reply in reply([bodyOnly.path, scope.appendingPathComponent("notes.txt").path]) }
controller.setQueryResultsVisible(true)
wait("Resumed short query includes the new body match") {
    Set(results.map(\.name)) == ["进程说明.txt", "notes.txt", "another-note.txt"]
}
precondition(controller.testQueryDiagnostics.submitted == beforeBodyChange + 1)
print("PASS one resumed short query includes body changes made while covered")
// Disable with a request in flight: the old task cannot restore rows or keep busy state.
entered = false
controller.search("match-first")
wait("Request active before disable") { lock.lock(); defer { lock.unlock() }; return entered }
controller.options.enabled = false
obsoleteGate.signal()
pump(0.2)
precondition(!controller.isSearching && results.isEmpty)
controller.stopRuntime()
print("PASS disabled module cancels in-flight search and clears loading state")

import AppKit
import KeylaneCore

let base = URL(fileURLWithPath: ProcessInfo.processInfo.environment["KEYLANE_FILE_TEST_ROOT"]!)
let scope = base.appendingPathComponent("group")
try FileManager.default.createDirectory(at: scope, withIntermediateDirectories: true)
for i in 0..<24 {
    let folder = scope.appendingPathComponent("branch-\(i)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try Data("groupbodymarker \(i)".utf8).write(to: folder.appendingPathComponent("group-\(i).txt"))
}
let suite = "org.keylane.test.content-group." + UUID().uuidString
let prefs = UserDefaults(suiteName: suite)!
defer { prefs.removePersistentDomain(forName: suite) }
var options = FileSearchOptions(roots: [scope.path]); options.contentSearch = true; options.ignorePatterns = []
prefs.set(try JSONEncoder().encode(options), forKey: "fileSearchOptions")
prefs.set(options.roots, forKey: "fileSearchSelectedScopes")
let dir = base.appendingPathComponent("index")
let observer = try FileSearchIndex(url: dir.appendingPathComponent("index.sqlite"))
let controller = FileSearchController(directory: dir, preferences: prefs, watchChanges: false, startImmediately: false)
let lock = NSLock(), gate = DispatchSemaphore(value: 0)
var heldPaths: [String] = []
controller.testBeforeContentBatchCommit = { updates in
    guard updates.count > FileContentPacing.readLimit else { return }
    let shouldHold = lock.withLock {
        guard heldPaths.isEmpty else { return false }
        heldPaths = updates.prefix(2).map { $0.job.path }
        return true
    }
    if shouldHold { precondition(gate.wait(timeout: .now() + 15) == .success) }
}
func wait(_ message: String, _ condition: () throws -> Bool) {
    let deadline = Date().addingTimeInterval(15)
    while !(try! condition()), Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    precondition(try! condition(), message)
}
controller.startRuntime()
controller.search("group-")
wait("Extended body group reached commit seam") { lock.withLock { heldPaths.count == 2 } }
let targets = lock.withLock { heldPaths }
let changed = URL(fileURLWithPath: targets[0])
let denied = URL(fileURLWithPath: targets[1]).deletingLastPathComponent()
defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.path) }
let oldTime = try changed.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
try Data("replacementmarker new".utf8).write(to: changed, options: .atomic)
try FileManager.default.setAttributes([.modificationDate: oldTime], ofItemAtPath: changed.path)
try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: denied.path)
gate.signal()
wait("Other group members commit while replaced body remains unavailable") {
    try observer.search("groupbodymarker", options: options).count == 22
}
precondition(try! observer.search("groupbodymarker", options: options).allSatisfy { !targets.contains($0.url.path) })
precondition(try! observer.search("group-", options: options).count == 24)
precondition(try! observer.search("replacementmarker", options: options).isEmpty)
precondition(try! observer.hasEventDeferredContent())
controller.stopRuntime()
print("PASS grouped commit revalidates early same-mtime replacement and native read-permission loss without hiding unaffected rows")

// A cancellation after several SQL statements must roll back the whole group,
// not just the last few rows, and the durable jobs must survive a reopen.
let cancelDB = base.appendingPathComponent("cancel/index.sqlite")
func testRollback() throws {
    let store = try FileSearchIndex(url: cancelDB)
    for i in 0..<24 {
        let name = "rollback-\(i).txt"
        let row = FileIndexRecord(path: scope.appendingPathComponent(name).path, name: name, volume: "/",
                                  modified: 1, directory: false, symlink: false)
        try store.stageMetadata(row, root: scope.path, epoch: "c:fixture", contentSearch: true)
    }
    let jobs = try store.nextContentJobs(limit: FileContentPacing.commitLimit)
    precondition(jobs.count == 24)
    let updates = jobs.map { FileSearchIndex.ContentUpdate(job: $0, body: "rollbackmarker") }
    let original = store.writeDiagnostics
    var checks = 0
    do {
        try store.applyContent(updates, isCancelled: { checks += 1; return checks == 12 })
        preconditionFailure("Cancellation must abort the group")
    } catch is CancellationError {}
    precondition(store.writeDiagnostics == original)
}
try testRollback()
let reopened = try FileSearchIndex(url: cancelDB)
let remaining = try reopened.nextContentJobs(limit: FileContentPacing.commitLimit)
precondition(remaining.count == 24)
precondition(try! reopened.search("rollbackmarker", options: options).isEmpty)
precondition(try! reopened.applyContent(remaining.map { .init(job: $0, body: "rollbackmarker") }))
precondition(try! reopened.nextContentJobs().isEmpty)
precondition(try! reopened.search("rollbackmarker", options: options).count == 24)
print("PASS cancelled group rolls back all writes and safely resumes after reopen")

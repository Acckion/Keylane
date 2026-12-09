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
let reader = FileContentReader.Session()
for i in 0..<24 {
    let url = scope.appendingPathComponent("branch-\(i)/group-\(i).txt")
    let modified = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
    try observer.stageMetadata(.init(path: url.path, name: url.lastPathComponent, volume: "/", modified: modified.timeIntervalSince1970,
                                     directory: false, symlink: false), root: scope.path, epoch: "c:test", contentSearch: true)
}
let batch = try observer.nextContentJobs(limit: 24).map {
    try FileSearchIndex.ContentUpdate(job: $0, result: reader.readResult($0))
}
precondition(batch.count == 24)
let targets = batch.prefix(2).map { $0.job.path }
let changed = URL(fileURLWithPath: targets[0])
let denied = URL(fileURLWithPath: targets[1]).deletingLastPathComponent()
defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.path) }
let oldTime = try changed.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
try Data("replacementmarker new".utf8).write(to: changed, options: .atomic)
try FileManager.default.setAttributes([.modificationDate: oldTime], ofItemAtPath: changed.path)
try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: denied.path)
let verified = batch.map { update -> FileSearchIndex.ContentUpdate in
    do { try reader.validateForCommit(update); return update }
    catch { return .init(job: update.job, body: nil, failure: FileContentReader.classify(error)) }
}
precondition(try! observer.applyContent(verified))
precondition(try! observer.search("groupbodymarker", options: options).count == 22)
precondition(try! observer.search("groupbodymarker", options: options).allSatisfy { !targets.contains($0.url.path) })
precondition(try! observer.search("group-", options: options).count == 24)
precondition(try! observer.search("replacementmarker", options: options).isEmpty)
precondition(try! observer.hasEventDeferredContent())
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

import AppKit
import KeylaneCore
setbuf(stdout, nil)
let base = URL(fileURLWithPath: ProcessInfo.processInfo.environment["KEYLANE_FILE_TEST_ROOT"]!)
let scope = base.appendingPathComponent("scope")
try FileManager.default.createDirectory(at: scope, withIntermediateDirectories: true)
let parent = scope.appendingPathComponent("parent")
let nested = parent.appendingPathComponent("nested")
let neighbor = scope.appendingPathComponent("parent-sibling")
for directory in [nested, neighbor] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
let file = nested.appendingPathComponent("document.txt")
let unrelated = neighbor.appendingPathComponent("other.txt")
try Data("reusablebody fixture".utf8).write(to: file)
try Data("unrelatedbody fixture".utf8).write(to: unrelated)
// Only explicit Core jobs can enter the retained permission/retry machinery.
let db = try FileSearchIndex(url: base.appendingPathComponent("index/index.sqlite"))
func stage(_ url: URL) throws {
    let modified = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
    try db.stageMetadata(.init(path: url.path, name: url.lastPathComponent, volume: "/", modified: modified.timeIntervalSince1970,
                               directory: false, symlink: false), root: scope.path, epoch: "c:test", contentSearch: true)
}
try stage(file)
try stage(unrelated)
let jobs = try db.nextContentJobs(certifiedOnly: true)
precondition(jobs.count == 2)
for job in jobs { try db.failContent(job, reason: .permission) }
precondition(try! db.nextContentRetry() == nil)
try stage(file)
try stage(unrelated)
precondition(try! db.nextContentJobs().isEmpty)
precondition(try! !db.wakePermissionContent(under: parent.path, ownedBy: neighbor.path))
precondition(try! db.wakePermissionContent(under: parent.path, ownedBy: scope.path))
let ready = try db.nextContentJobs()
precondition(ready.map(\.path) == [file.path])
let stale = jobs.first { $0.path == file.path }!
try db.failContent(stale, reason: .permission)
let current = try db.nextContentJobs()
precondition(current.count == 1 && current[0].token == ready[0].token && current[0].revision == ready[0].revision)
let body = try FileContentReader.read(ready[0])
precondition(body.contains("reusablebody"))
precondition(try! db.completeContent(ready[0], body: body))
precondition(try! db.hasEventDeferredContent())
precondition(try! db.wakePermissionContent(under: neighbor.path, ownedBy: scope.path))
let other = try db.nextContentJob()!
precondition(other.path == unrelated.path)
let now = Date()
try db.failContent(other, reason: .transient, now: now, jitter: 1)
let retry = try db.nextContentRetry()!
precondition(retry > now)
precondition(try! db.nextContentJob(now: now) == nil)
precondition(try! db.nextContentJob(now: retry.addingTimeInterval(1))?.path == unrelated.path)
print("PASS explicit jobs respect owner, nested permission recovery, stale failures and transient backoff")

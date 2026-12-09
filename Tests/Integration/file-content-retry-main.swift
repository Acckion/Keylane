import AppKit
import CoreServices
import SQLite3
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
let suite = "org.keylane.content-retry." + UUID().uuidString
let prefs = UserDefaults(suiteName: suite)!
defer { prefs.removePersistentDomain(forName: suite) }
var options = FileSearchOptions(roots: [scope.path]); options.contentSearch = true; options.ignorePatterns = []
prefs.set(try JSONEncoder().encode(options), forKey: "fileSearchOptions")
prefs.set(options.roots, forKey: "fileSearchSelectedScopes")
// Prepare the isolated observer store before the controller opens its own connections.
let db = try FileSearchIndex(url: base.appendingPathComponent("index/index.sqlite"))
let lock = NSLock(), gate = DispatchSemaphore(value: 0)
var permitted = false, holdNext = false, held = false, calls = 0
let quiet = ProcessInfo.processInfo.environment["KEYLANE_VERIFY_LIVE_QUIET_ONLY"] == "1"
let controller = FileSearchController(directory: base.appendingPathComponent("index"), preferences: prefs, startImmediately: false, contentExtractor: { job, cancelled in
    lock.lock(); calls += 1; let allowed = permitted, hold = holdNext; holdNext = false; if hold { held = true }; lock.unlock()
    guard allowed else { throw FileContentReader.Failure.permission }
    if hold { gate.wait() }
    return try FileContentReader.read(job, cancelled: cancelled)
})
func wait(_ label: String, _ condition: () throws -> Bool) throws {
    let end = Date().addingTimeInterval(30)
    while try !condition(), Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    precondition(try! condition(), label + ": " + controller.indexStatus)
}
if quiet { controller.testQuietIndexEventID = 42 }
controller.startRuntime()
controller.search("document")
try wait("both permission waits persist") {
    lock.lock(); let ready = calls >= 2; lock.unlock()
    return try ready && db.hasEventDeferredContent() && db.nextContentJob() == nil && !controller.indexing
}
precondition(quiet || controller.testHasNativeFileWatcher, "Native FSEvents unavailable in this runner; notification and reuse stages were not exercised")
lock.lock(); let blockedCalls = calls; lock.unlock()
RunLoop.current.run(until: Date().addingTimeInterval(2))
lock.lock(); let stable = calls == blockedCalls; lock.unlock()
precondition(stable && (try! db.nextContentRetry()) == nil, "Permission failures must not continuously retry")
print("PASS permission failure persists without periodic extraction or retry deadline")
lock.lock(); permitted = true; lock.unlock()
let ordinary = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagItemCreated)
let permission = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagItemInodeMetaMod)
controller.testIndexEvents(paths: [parent.path], flags: [ordinary])
try wait("ordinary recursive scan settled") { controller.testEventsIdle }
lock.lock(); let unchanged = calls == blockedCalls; lock.unlock()
precondition(unchanged, "An unrelated recursive scan woke permission waiters")
controller.testIndexEvents(paths: [parent.path], flags: [permission])
try wait("parent permission notification wakes nested extraction") { try !db.search("reusablebody", options: options).isEmpty }
precondition(try! db.search("unrelatedbody", options: options).isEmpty)
precondition(try! db.hasEventDeferredContent(), "Neighboring permission wait must remain parked")
print("PASS scoped parent permission notification wakes its nested file but not the adjacent path; ordinary scans do not wake")
controller.testIndexEvents(paths: [unrelated.path], flags: [FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile | kFSEventStreamEventFlagItemInodeMetaMod)])
try wait("direct file notification still wakes a permission wait") {
    try !db.search("unrelatedbody", options: options).isEmpty
}
print("PASS direct file permission notification still wakes and validates body")
var raw: OpaquePointer?
precondition(sqlite3_open(base.appendingPathComponent("index/index.sqlite").path, &raw) == SQLITE_OK)
defer { sqlite3_close(raw) }
precondition(sqlite3_exec(raw, "CREATE TABLE body_changes(n); CREATE TRIGGER count_body_changes AFTER UPDATE OF body ON files WHEN old.body IS NOT new.body BEGIN INSERT INTO body_changes VALUES(1); END", nil, nil, nil) == SQLITE_OK)
lock.lock(); holdNext = true; lock.unlock()
try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(1)], ofItemAtPath: file.path)
if quiet { controller.testIndexEvents(paths: [file.path], flags: [FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile | kFSEventStreamEventFlagItemModified)]) }
try wait("real file event revalidates") { lock.lock(); defer { lock.unlock() }; return held }
precondition(try! db.search("reusablebody", options: options).isEmpty, "Unvalidated retained body leaked into search")
precondition(try! !db.search("document", options: options).isEmpty, "Filename must remain searchable")
gate.signal()
try wait("same body reused") { try !db.search("reusablebody", options: options).isEmpty && db.nextContentJob() == nil }
var q: OpaquePointer?
precondition(sqlite3_prepare_v2(raw, "SELECT count(*) FROM body_changes", -1, &q, nil) == SQLITE_OK)
precondition(sqlite3_step(q) == SQLITE_ROW && sqlite3_column_int(q,0) == 0, "Equal body must never be cleared then rewritten")
sqlite3_finalize(q)
print("PASS \(quiet ? "injected" : "real") modification event hides stale matches and reuses equal body without body changes")
// Hold the actual failed extraction result before its writer dispatch.
let oldFailureGate = DispatchSemaphore(value: 0)
var bufferedFailure = false, processedRecovery = false
controller.testBeforeContentBatchCommit = { updates in
    guard updates.contains(where: { $0.job.path == file.path && $0.body == nil && $0.failure == .permission }) else { return }
    lock.lock()
    let first = !bufferedFailure
    bufferedFailure = true
    lock.unlock()
    if first { precondition(oldFailureGate.wait(timeout: .now() + 20) == .success) }
}
controller.testAfterPermissionWake = {
    lock.lock(); processedRecovery = true; lock.unlock()
}
lock.lock(); permitted = false; lock.unlock()
try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_001)], ofItemAtPath: file.path)
controller.testIndexEvents(paths: [file.path], flags: [FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile | kFSEventStreamEventFlagItemModified)])
try wait("old certified permission failure is buffered") { lock.withLock { bufferedFailure } }
precondition(try! db.nextContentJob()?.path == file.path, "The failed job must still be eligible before its old result commits")
lock.lock(); permitted = true; lock.unlock()
// A positive assertion on writer work, not a timer or idle-state guess.
controller.testIndexEvents(paths: [parent.path], flags: [permission])
try wait("recovery reached writer before old failure") { lock.withLock { processedRecovery } }
oldFailureGate.signal()
try wait("fresh authorized retry after older result is submitted") {
    try !db.search("reusablebody", options: options).isEmpty && db.nextContentJob() == nil
}
precondition(try! !db.hasEventDeferredContent(), "The old permission failure parked the recovered job")
print("PASS buffered old permission failure cannot park a job after scoped recovery; fresh retry publishes verified body")
controller.testBeforeContentBatchCommit = nil
let modifiedFlag = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile | kFSEventStreamEventFlagItemModified)
let beforeDuplicates = lock.withLock { calls }
controller.testIndexEvents(paths: Array(repeating: file.path, count: 100), flags: Array(repeating: modifiedFlag, count: 100))
try wait("duplicate file events settle") { controller.testEventsIdle }
precondition(lock.withLock { calls == beforeDuplicates }, "An unchanged, verified body must not be queued again")
precondition(try! db.nextContentJobs().isEmpty)
print("PASS 100 duplicate file events reuse unchanged body without extraction")

let mtime = try URL(fileURLWithPath: file.path).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
let oldSize = try Data(contentsOf: file).count
let newBody = Data("replacedbodymarkerxx".utf8)
precondition(newBody.count == oldSize)
try newBody.write(to: file, options: .atomic)
try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: file.path)
let restoredTime = try URL(fileURLWithPath: file.path).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
precondition(restoredTime == mtime)
if quiet { controller.testIndexEvents(paths: [file.path], flags: [modifiedFlag]) }
try wait("same-mtime replacement matches the new body") { try db.search("replacedbodymarkerxx", options: options).count == 1 }
precondition(try! db.search("reusablebody", options: options).isEmpty)
print("PASS same-size same-mtime replacement is reindexed via \(quiet ? "injected" : "native") file events")
controller.stopRuntime()

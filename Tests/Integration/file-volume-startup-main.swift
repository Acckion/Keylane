import AppKit
import CoreServices
import Foundation
import KeylaneCore
import SQLite3

setbuf(stdout, nil)
let env = ProcessInfo.processInfo.environment
let base = URL(fileURLWithPath: env["KEYLANE_FILE_TEST_ROOT"]!).appendingPathComponent("volume-startup")
let first = base.appendingPathComponent("first")
let second = base.appendingPathComponent("second")
let store = base.appendingPathComponent("store")
let roots = [first.path, second.path]
var options = FileSearchOptions(roots: roots)
options.ignorePatterns = []
options.contentSearch = false
let suite = "org.keylane.volume-startup." + base.deletingLastPathComponent().lastPathComponent
let prefs = UserDefaults(suiteName: suite)!
let fm = FileManager.default
let dbURL = store.appendingPathComponent("index.sqlite")

func file(_ root: URL, _ name: String) -> URL { root.appendingPathComponent(name) }
func write(_ root: URL, _ name: String) throws { try Data("synthetic".utf8).write(to: file(root, name)) }
func pump() { RunLoop.current.run(until: Date().addingTimeInterval(0.03)) }
func eventually(_ description: String, _ check: () throws -> Bool) throws {
    let until = Date().addingTimeInterval(45)
    while try !check(), Date() < until { pump() }
    let success = try check()
    precondition(success, description)
}
func durableMarker(for path: String) -> String? {
    var connection: OpaquePointer?
    precondition(sqlite3_open_v2(dbURL.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
    defer { sqlite3_close(connection) }
    var statement: OpaquePointer?
    precondition(sqlite3_prepare_v2(connection, "SELECT epoch FROM file_seen WHERE path=?", -1, &statement, nil) == SQLITE_OK)
    defer { sqlite3_finalize(statement) }
    let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    precondition(sqlite3_bind_text(statement, 1, path, -1, copy) == SQLITE_OK)
    let step = sqlite3_step(statement)
    if step == SQLITE_DONE { return nil }
    precondition(step == SQLITE_ROW)
    return sqlite3_column_text(statement, 0).map { String(cString: $0) }
}
func successfulChild(_ mode: String) throws {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = [mode]
    try child.run()
    child.waitUntilExit()
    precondition(child.terminationStatus == 0, "Failed independent process: \(mode)")
}

let mode = CommandLine.arguments.dropFirst().first
if mode == nil {
    // Hold the classifier across another callback. The second batch must
    // transfer immediately and the first overflow must fence all later events.
    let inbox = VolumeReplayInbox(capacity: 2300)
    let gate = DispatchSemaphore(value: 0), drained = DispatchSemaphore(value: 0)
    let entered = DispatchSemaphore(value: 0)
    var deliveries: [UInt64] = []
    let receive = inbox.receiver { batch in
        if batch?.first?.id == 1 { entered.signal(); precondition(gate.wait(timeout: .now() + 3) == .success) }
        deliveries.append(batch?.first?.id ?? 0)
    }
    receive([.init(path: "a", flags: 0, id: 1)])
    precondition(entered.wait(timeout: .now() + 3) == .success)
    for id in 2...4 { receive([.init(path: "b", flags: 0, id: UInt64(id))]) }
    let peer = inbox.receiver { _ in drained.signal() }
    peer([.init(path: "c", flags: 0, id: 5)])
    gate.signal()
    precondition(drained.wait(timeout: .now() + 3) == .success)
    precondition(deliveries == [1, 2, 0])
    print("PASS slow classification does not block native delivery and overflow fences later events")

    defer { prefs.removePersistentDomain(forName: suite) }
    for path in [first, second, store] { try fm.createDirectory(at: path, withIntermediateDirectories: true) }
    for i in 0..<1000 { try write(first, "ordinary-fixture-\(i).txt") }
    try write(first, "replace-on-restart.txt")
    try write(second, "fallback-root-old.txt")
    for i in 0..<600 { try write(second, "fallback-sibling-\(i).txt") }
    Thread.sleep(forTimeInterval: 1)
    // Separate real processes share only the same temporary settings and SQLite file.
    print("Running independent native baseline")
    try successfulChild("baseline")
    let db = try FileSearchIndex(url: dbURL)
    let point = try db.volumeRecovery(root: first.path)
    precondition(point != nil, "The first process did not save a real per-device baseline")
    let stale = try db.beginVolumeRecovery(root: second.path)!
    db.abandonVolumeRecovery(stale)
    try fm.moveItem(at: file(first, "replace-on-restart.txt"), to: file(first, "renamed-offline.txt"))
    try write(first, "new-offline.txt")
    try fm.removeItem(at: file(second, "fallback-root-old.txt"))
    try write(second, "fallback-root-new.txt")
    Thread.sleep(forTimeInterval: 1)
    try successfulChild("restart")
    try successfulChild("quiet")
    try successfulChild("after-shallow")
    let secondPoint = try db.volumeRecovery(root: second.path)!
    let future = secondPoint.point.eventID + 10_000_000
    let forged = FileIndexVolumeHistory.Checkpoint(identity: secondPoint.point.identity,
        configuration: secondPoint.point.configuration, eventID: future, anchors: secondPoint.point.anchors)
    let replacing = try db.beginVolumeRecovery(root: second.path)!
    let wrote = try db.completeVolumeRecovery(replacing, record: .init(point: forged), whileCurrent: { true })
    precondition(wrote)
    try successfulChild("future")
    let moved = base.appendingPathComponent("disconnected-peer")
    try fm.moveItem(at: second, to: moved)
    try fm.createDirectory(at: second, withIntermediateDirectories: true)
    try write(second, "fallback-root-new.txt")
    try write(second, "new-volume-root.txt")
    Thread.sleep(forTimeInterval: 1)
    try successfulChild("replaced")
    print("PASS independent processes recover, reject an impossible cursor and isolate a replaced peer")
    try successfulChild("cursor-loss")
    try successfulChild("proof-next-restart")
    for root in roots {
        let prior = try db.volumeRecovery(root: root)!.point
        let invalid = FileIndexVolumeHistory.Checkpoint(identity: prior.identity, configuration: prior.configuration,
            eventID: prior.eventID + 10_000_000, anchors: prior.anchors)
        let scan = try db.beginVolumeRecovery(root: root)!
        let saved = try db.completeVolumeRecovery(scan, record: .init(point: invalid), whileCurrent: { true })
        precondition(saved)
    }
    try successfulChild("all-invalid")
} else {
    let controller = FileSearchController(directory: store, preferences: prefs, defaultOptions: options, startImmediately: false)
    if mode == "baseline" {
        prefs.set(try JSONEncoder().encode(options), forKey: "fileSearchOptions")
        prefs.set(roots, forKey: "fileSearchSelectedScopes")
        // Recreate after saving the fixture scopes, without relying on live preference notifications.
        let db = try FileSearchIndex(url: dbURL)
        let initial = FileSearchController(directory: store, preferences: prefs)
        try eventually("Cold database did not open") { !initial.testRestoringIndex }
        precondition(!initial.indexing && initial.testFullIndexScans == 0 && initial.testEventEmitter() == nil)
        precondition(initial.testQueryDiagnostics.submitted == 0)
        initial.search("ordinary-fixture", standalone: false)
        initial.search("ordinary-fixture", standalone: false)
        try eventually("Initial native baseline did not save both independent cursors") {
            try initial.testFullIndexScans == 1 && !initial.indexing &&
                db.volumeRecovery(root: first.path) != nil && db.volumeRecovery(root: second.path) != nil
        }
        initial.stopRuntime()
        print("PASS first process seeded scopes from real device history")
    } else if mode == "all-invalid" {
        controller.startRuntime()
        try eventually("Invalid cursors did not settle") { !controller.testRestoringIndex }
        precondition(controller.testFullIndexScans == 0 && controller.testEventEmitter() == nil)
        precondition(controller.testQueryDiagnostics.submitted == 0 && !controller.indexing)
        controller.search("ordinary-fixture", standalone: false)
        try eventually("Rejected history needs a fresh baseline") {
            controller.testFullIndexScans == 1 && !controller.indexing && !controller.testRestoringIndex
        }
        controller.stopRuntime()
        print("PASS all invalid volume cursors defer a single baseline until the first query")
    } else if mode == "proof-next-restart" {
        let db = try FileSearchIndex(url: dbURL)
        let initiallyA = try db.volumeRecovery(root: first.path)
        let initiallyB = try db.volumeRecovery(root: second.path)
        precondition(initiallyA != nil && initiallyB != nil)
        let lock = NSLock()
        var enumerated = false
        controller.testBeforeEnumeratingDirectory = { _ in lock.withLock { enumerated = true } }
        var completed = false
        controller.testScanCompleted = { _, _ in completed = true }
        controller.startRuntime()
        try eventually("Restart after guarded updates did not finish") {completed && !controller.indexing }
        let found = try db.search("peer-while-first-scans", options: options)
        precondition(controller.testFullIndexScans == 0 && !lock.withLock { enumerated } && !found.isEmpty)
        print("PASS guarded peer update and cache exclusion both survive cold startup without directory enumeration")
        controller.stopRuntime()
    } else {
        let lock = NSLock()
        var traversed = Set<String>()
        controller.testBeforeEnumeratingDirectory = { path in _ = lock.withLock { traversed.insert(path) } }
        var scans = 0
        // Exercise staged recovery with a real device stream and no synthetic
        // mass filesystem writes. The first scope has an offline rename and add.
        if mode == "restart" { controller.testStartupReplayPageSize = 2 }
        controller.testScanCompleted = { _, _ in scans += 1 }
        let db = try FileSearchIndex(url: dbURL)
        controller.startRuntime()
        try eventually("Startup recovery did not complete without a search") { scans > 0 && !controller.indexing }
        precondition(controller.lastPublishedQuery.isEmpty && controller.testQueryDiagnostics.submitted == 0)
        precondition(controller.testFullIndexScans == 0, "Replay unexpectedly performed a full crawl")
        let paths = lock.withLock { traversed }
        precondition(!paths.contains(first.path), "Known history still enumerated all 1000 sibling files")
        if mode == "restart" || mode == "future" || mode == "replaced" {
            precondition(paths.contains(second.path), "Unproved root was not locally reconciled")
        }
        if mode == "restart" {
            let (metadata, marks) = controller.testWriterMetadataAndSeenWrites
            precondition(metadata <= 25 && marks == 0, "Mixed recovery unnecessarily rewrote unchanged sibling rows or durable marks")
            precondition(try! db.search("fallback-sibling-599", options: options).count == 1)
            print("PASS mixed recovery keeps unchanged fallback siblings with metadata=\(metadata) durable_marks=\(marks)")
        }
        if mode == "quiet" || mode == "after-shallow" {
            precondition(paths.isEmpty, "An already proved root was unexpectedly crawled")
        }
        let old = try db.search("replace-on-restart", options: options)
        let renamed = try db.search("renamed-offline", options: options)
        let added = try db.search("new-offline", options: options)
        let fallback = try db.search("fallback-root-new", options: options)
        let stale = try db.search("fallback-root-old", options: options)
        precondition(old.isEmpty && stale.isEmpty && renamed.count == 1 && added.count == 1 && fallback.count == 1)
        if mode == "replaced" {
            let newOwnerResult = try db.search("new-volume-root", options: options)
            precondition(newOwnerResult.count == 1)
        }
        if mode == "quiet" {
            let original = try db.volumeRecovery(root: first.path)!
            let live = file(first, "native-live-after-recovery.txt")
            try write(first, live.lastPathComponent)
            try eventually("Native live incremental update completed") {
                try controller.testEventPipelineIdle && db.search("native-live-after-recovery", options: options).count == 1
            }
            let retained = try db.volumeRecovery(root: first.path)
            precondition(retained?.point == original.point, "Native incremental change threw away or advanced the proved cursor")
            print("PASS native incremental write retains the original device cursor")

            // Feed one deterministic notification while keeping the device and
            // live watcher real. Unlike creation, it has no structural flags.
            let previous = scans
            precondition(durableMarker(for: live.path) == nil, "Native creation must not persist a scratch marker")
            controller.testIndexEvents(paths: [live.path], flags: [FSEventStreamEventFlags(
                kFSEventStreamEventFlagItemModified | kFSEventStreamEventFlagItemIsFile)])
            try eventually("Shallow notification did not complete") { scans > previous && controller.testEventPipelineIdle }
            precondition(durableMarker(for: live.path) == nil)
            let shallow = try db.volumeRecovery(root: first.path)
            precondition(shallow == retained)
            print("PASS creation and unchanged notification leave no scratch marker and preserve the native volume proof")
        }
        if mode == "after-shallow" {
            let live = try db.search("native-live-after-recovery", options: options)
            precondition(live.map(\.id) == [file(first, "native-live-after-recovery.txt").path])
            print("PASS new process reuses both proofs after a shallow notification")
        }
        if mode == "cursor-loss" {
            // Both real volume checkpoints exist after cold startup.
            let a = try db.volumeRecovery(root: first.path)
            let b = try db.volumeRecovery(root: second.path)
            precondition(a != nil && b != nil, "Need two proved scopes")
            let gate = DispatchSemaphore(value: 0)
            let lock = NSLock()
            var held = false
            let original = file(first, "ordinary-fixture-0.txt")
            controller.testBeforeCommitMetadata = { path in
                guard path == first.path else { return }
                let firstHit = lock.withLock { let firstHit = !held; held = true; return firstHit }
                if firstHit { _ = gate.wait(timeout: .now()+15) }
            }

            // Hold the first root's metadata scan after its tokens are seeded.
            // A native filesystem event in the other root still uses live patch.
            let startScans = scans
            controller.testIndexEvents(paths: [original.path], flags: [FSEventStreamEventFlags(
                kFSEventStreamEventFlagItemModified | kFSEventStreamEventFlagItemIsFile)])
            try eventually("First root scan did not reach barrier") { lock.withLock { held } }
            let heldB = try db.volumeRecovery(root: second.path)
            precondition(heldB == b, "Unchanged second scope was already invalidated")
            let newB = file(second,"peer-while-first-scans.txt")
            var patchAccepted: Bool?
            controller.testDidDecideLivePatch = { staged, accepted in
                if staged.contains(newB.path) { lock.withLock { patchAccepted = accepted.contains(newB.path) } }
            }
            try write(second,newB.lastPathComponent)
            try eventually("Native peer live patch decision was not reached") {
                controller.indexing && lock.withLock { patchAccepted != nil }
            }
            let patchedB = try db.volumeRecovery(root: second.path)
            let patchedA = try db.volumeRecovery(root: first.path)
            precondition(lock.withLock { patchAccepted == false } && patchedB == b && patchedA == a,
                         "Early write invalidated a proof it did not own")
            gate.signal()
            try eventually("Peer follow-up did not complete") {
                try scans >= startScans + 2 && controller.testEventPipelineIdle
                    && db.search("peer-while-first-scans", options: options).count == 1
            }
            let settledB = try db.volumeRecovery(root: second.path)
            let settledA = try db.volumeRecovery(root: first.path)
            precondition(settledB?.point == b?.point && settledA?.point == a?.point)
            print("PASS a live peer patch waits for its own reconciliation and preserves both proved cursors")

            // Reproduce separately with the first scope's healthy proof.
            // The scanner discovers a built-in ignored directory after begin.
            let beforeCache = scans
            let cache = first.appendingPathComponent("node_modules")
            try fm.createDirectory(at: cache, withIntermediateDirectories: false)
            try eventually("Automatic cache exclusion did not settle") {
                scans > beforeCache && controller.testEventPipelineIdle &&
                    controller.automaticExclusions.contains { $0.path == cache.path }
            }
            let afterCache = try db.volumeRecovery(root: first.path)
            let cacheResults = try db.search("node_modules", options: options)
            precondition(afterCache?.point.eventID == settledA?.point.eventID
                         && afterCache?.point.configuration != settledA?.point.configuration && cacheResults.isEmpty)
            print("PASS discovery of a new automatic exclusion purges the subtree and preserves the historic event position")
        }
        controller.stopRuntime()
        print("PASS \(mode!): no crawl of known root; processed appropriate fallback paths")
    }
}

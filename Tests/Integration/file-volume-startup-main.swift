import AppKit
import Foundation
import KeylaneCore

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
    defer { prefs.removePersistentDomain(forName: suite) }
    for path in [first, second, store] { try fm.createDirectory(at: path, withIntermediateDirectories: true) }
    for i in 0..<1000 { try write(first, "ordinary-fixture-\(i).txt") }
    try write(first, "replace-on-restart.txt")
    try write(second, "fallback-root-old.txt")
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
} else {
    let controller = FileSearchController(directory: store, preferences: prefs, defaultOptions: options, startImmediately: false)
    if mode == "baseline" {
        prefs.set(try JSONEncoder().encode(options), forKey: "fileSearchOptions")
        prefs.set(roots, forKey: "fileSearchSelectedScopes")
        // Recreate after saving the fixture scopes, without relying on live preference notifications.
        let db = try FileSearchIndex(url: dbURL)
        let initial = FileSearchController(directory: store, preferences: prefs)
        initial.search("ordinary-fixture", standalone: false)
        try eventually("Initial native baseline did not save both independent cursors") {
            try initial.testFullIndexScans == 1 && !initial.indexing &&
                db.volumeRecovery(root: first.path) != nil && db.volumeRecovery(root: second.path) != nil
        }
        initial.stopRuntime()
        print("PASS first process seeded scopes from real device history")
    } else {
        let lock = NSLock()
        var traversed = Set<String>()
        controller.testBeforeEnumeratingDirectory = { path in _ = lock.withLock { traversed.insert(path) } }
        var scans = 0
        controller.testScanCompleted = { _, _ in scans += 1 }
        let db = try FileSearchIndex(url: dbURL)
        controller.startRuntime()
        controller.search("renamed-offline", standalone: false)
        try eventually("Startup recovery did not complete") { scans > 0 && !controller.indexing }
        precondition(controller.testFullIndexScans == 0, "Replay unexpectedly performed a full crawl")
        let paths = lock.withLock { traversed }
        precondition(!paths.contains(first.path), "Known history still enumerated all 1000 sibling files")
        if mode == "restart" || mode == "future" || mode == "replaced" {
            precondition(paths.contains(second.path), "Unproved root was not locally reconciled")
        }
        if mode == "quiet" { precondition(!paths.contains(second.path), "Quiet root was unexpectedly crawled") }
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
            try write(first, "native-live-after-recovery.txt")
            try eventually("Native live incremental update completed") {
                try controller.testEventsIdle && db.search("native-live-after-recovery", options: options).count == 1
            }
            let retained = try db.volumeRecovery(root: first.path)
            precondition(retained?.point == original.point, "Native incremental change threw away or advanced the proved cursor")
            print("PASS native incremental write retains the original device cursor")
        }
        controller.stopRuntime()
        print("PASS \(mode!): no crawl of known root; processed appropriate fallback paths")
    }
}

import Darwin
import Foundation
import KeylaneCore
import SQLite3

setbuf(stdout, nil)
let base = URL(fileURLWithPath: ProcessInfo.processInfo.environment["KEYLANE_FILE_TEST_ROOT"]!)
let mode = ProcessInfo.processInfo.environment["KEYLANE_INDEX_BENCH_MODE"]!
precondition(["names", "verified", "backlog"].contains(mode))
let scope = base.appendingPathComponent("fixture-" + mode)
let database = base.appendingPathComponent(mode + ".sqlite")
try FileManager.default.createDirectory(at: scope, withIntermediateDirectories: true)
let count = Int(ProcessInfo.processInfo.environment["KEYLANE_INDEX_BENCH_FILES"] ?? "512")!
precondition((512...4096).contains(count))
let changed = 32
let body = "keylane-unique-body-marker " + String(repeating: "synthetic document fixture\n", count: 128)
let files = (0..<count).map { scope.appendingPathComponent("fixture-\($0).txt") }
let store = try FileSearchIndex(url: database)
let content = mode != "names"
let commitLimit = Int(ProcessInfo.processInfo.environment["KEYLANE_INDEX_BENCH_COMMIT_LIMIT"] ?? "8")!
precondition([FileContentPacing.readLimit, FileContentPacing.commitLimit].contains(commitLimit))
let releaseCache = ProcessInfo.processInfo.environment["KEYLANE_INDEX_BENCH_RETAIN_CACHE"] != "1"

@_silgen_name("proc_pid_rusage")
func readUsage(_ pid: Int32, _ flavor: Int32, _ data: UnsafeMutableRawPointer) -> Int32

func usage() -> rusage_info_v4 {
    var value = rusage_info_v4()
    let rc = withUnsafeMutablePointer(to: &value) { readUsage(getpid(), RUSAGE_INFO_V4, UnsafeMutableRawPointer($0)) }
    precondition(rc == 0)
    return value
}
func size(_ url: URL) -> Int {
    (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
}
func sql(_ statement: String) {
    var db: OpaquePointer?
    precondition(sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
    defer { sqlite3_close(db) }
    precondition(sqlite3_exec(db, statement, nil, nil, nil) == SQLITE_OK, statement)
}
func measure(_ phase: String, _ block: () throws -> Int) rethrows {
    let old = store.writeDiagnostics
    let begin = usage()
    let start = ProcessInfo.processInfo.systemUptime
    let jobs = try block()
    let end = usage()
    let elapsed = ProcessInfo.processInfo.systemUptime - start
    let new = store.writeDiagnostics
    var timebase = mach_timebase_info_data_t()
    mach_timebase_info(&timebase)
    let cpuNS = Double(end.ri_user_time - begin.ri_user_time + end.ri_system_time - begin.ri_system_time)
        * Double(timebase.numer) / Double(timebase.denom)
    let result: [String: Any] = [
        "mode": mode, "phase": phase, "release_cache": releaseCache, "commit_limit": commitLimit, "fixture_files": count, "elapsed_s": elapsed, "cpu_ms": cpuNS / 1e6,
        "process_read_bytes": end.ri_diskio_bytesread - begin.ri_diskio_bytesread,
        "process_write_bytes": end.ri_diskio_byteswritten - begin.ri_diskio_byteswritten,
        "billed_cpu_energy_nj": end.ri_billed_energy - begin.ri_billed_energy, "process_logical_write_bytes": end.ri_logical_writes - begin.ri_logical_writes, "end_footprint_bytes": end.ri_phys_footprint,
        "db_file_bytes": size(database), "wal_file_bytes": size(URL(fileURLWithPath: database.path + "-wal")),
        "transactions": new.transactions - old.transactions,
        "metadata_writes": new.metadataWrites - old.metadataWrites,
        "body_writes": new.contentWrites - old.contentWrites,
        "body_equal_or_stale": new.contentSkips - old.contentSkips, "jobs_read_or_applied": jobs
    ]
    print(String(decoding: try! JSONSerialization.data(withJSONObject: result, options: .sortedKeys), as: UTF8.self))
}
func record(_ url: URL) throws -> FileIndexRecord {
    let modified = try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
    return .init(path: url.path, name: url.lastPathComponent, volume: "/", modified: modified.timeIntervalSince1970,
                 directory: false, symlink: false)
}
func stage(_ paths: [URL], epoch: String, revalidate: Bool = false) throws {
    let session = FileContentReader.Session()
    for first in stride(from: 0, to: paths.count, by: 128) {
        let rows = try paths[first..<min(first + 128, paths.count)].map(record)
        let proofs = try rows.map { row -> FileContentReader.Proof? in
            guard try store.needsContentProof(row, root: scope.path, contentSearch: content, force: revalidate) else { return nil }
            let candidate = revalidate ? try store.verifiedBodyProof(path: row.path, root: scope.path) : nil
            return session.certify(path: row.path, owner: scope.path, modified: row.modified,
                                   reuseCandidate: candidate, cancelled: { false })
        }
        try store.transaction {
            for (row, proof) in zip(rows, proofs) {
                try store.stagePreparedMetadata(row, root: scope.path, epoch: epoch, contentSearch: content,
                                               revalidateUnchangedBody: revalidate, proof: proof)
            }
        }
    }
}
func drain() throws -> Int {
    var n = 0
    while true {
        let jobs = try store.nextContentJobs(limit: commitLimit, certifiedOnly: true)
        if jobs.isEmpty { return n }
        // Aggregate phase costs across batches without logging or statting per file.
        var updates: [FileSearchIndex.ContentUpdate] = []
        var session = FileContentReader.Session()
        var bytes = 0
        let started = ProcessInfo.processInfo.systemUptime
        for job in jobs {
            if !updates.isEmpty && (bytes >= FileContentPacing.softBodyByteLimit
                || ProcessInfo.processInfo.systemUptime - started >= FileContentPacing.softReadSeconds) { break }
            if updates.count.isMultiple(of: FileContentPacing.readLimit), !updates.isEmpty {
                session = FileContentReader.Session()
            }
            let result = try session.readResult(job)
            bytes += result.body.utf8.count
            updates.append(.init(job: job, result: result))
        }
        if updates.count > FileContentPacing.readLimit {
            for (index, update) in updates.enumerated() {
                if index.isMultiple(of: FileContentPacing.readLimit) { session = FileContentReader.Session() }
                try session.validateForCommit(update)
            }
        }
        try store.applyContent(updates)
        if releaseCache { store.releaseCachedPages() }
        n += updates.count
    }
}
for file in files { try Data(body.utf8).write(to: file) }
try stage(files, epoch: content ? "c:seed" : "n:seed")
let seeded = try drain()
precondition(seeded == (content ? count : 0))
if mode == "backlog" {
    // Model an existing index from before verified-body certificates were stored.
    sql("DELETE FROM file_verified_body")
}
sql("PRAGMA wal_checkpoint(TRUNCATE)")
for file in files.prefix(changed) {
    // Identical deterministic metadata changes in all three modes, no text changes.
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: file.path)
}
let initialMetadataWrites = store.writeDiagnostics.metadataWrites
do {
    try measure("reconcile") {
        let epoch = content ? "c:probe" : "n:probe"
        try store.prepareTransientSeen(epoch: epoch)
        defer { try! store.discardTransientSeen(epoch: epoch) }
        try stage(files, epoch: epoch, revalidate: content)
        precondition(store.writeDiagnostics.metadataWrites - initialMetadataWrites == changed, "Metadata fixture must touch only the changed files")
        return 0
    }
    try measure("drain") {
        let n = try drain()
        precondition(n == (mode == "names" ? 0 : mode == "verified" ? changed : count), "Unexpected \(mode) queue count: \(n)")
        return n
    }
    measure("settle") { sql("PRAGMA wal_checkpoint(TRUNCATE)"); return 0 }
    let stats = try store.stats()
    precondition(stats.entries == count)
    let pending = try store.nextContentJobs()
    precondition(pending.isEmpty)
    var options = FileSearchOptions(roots: [scope.path])
    options.contentSearch = content
    options.ignorePatterns = []
    let found = try store.search("keylane-unique-body-marker", options: options, limit: count)
    precondition(found.count == (content ? min(count, 200) : 0))
} catch {
    fputs("Fixture failed: \(error)\n", stderr)
    exit(1)
}

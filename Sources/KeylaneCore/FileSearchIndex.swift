import Foundation
import SQLite3
import PDFKit

public struct FileIndexStats: Codable, Equatable {
    public var entries = 0, files = 0, directories = 0, symlinks = 0, invalid = 0, bytes = 0
    public var seconds: Double = 0
    public init() {}
}
public struct FileIndexRecord {
    public let path: String, name: String, volume: String
    public let modified: Double
    public let directory: Bool, symlink: Bool, external: Bool
    public init(path: String, name: String, volume: String, modified: Double, directory: Bool, symlink: Bool, external: Bool = false) { self.path = path; self.name = name; self.volume = volume; self.modified = modified; self.directory = directory; self.symlink = symlink; self.external = external }
}
public enum FileIndexError: LocalizedError {
    case database, diskSpace, newerSchema
    public var errorDescription: String? { switch self { case .database: return "文件索引操作失败，请检查储存空间。"; case .diskSpace: return "可用空间不足，已暂停索引。"; case .newerSchema: return "文件索引来自更新的版本，无法打开。" } }
}
/// Separate writer and reader instances share this WAL database. Call each instance
/// on its own serial queue. No clipboard or note schema is accessed.
public final class FileSearchIndex {
    private final class QueryCancellation { let check: () -> Bool; init(_ check: @escaping () -> Bool) { self.check = check } }
    private final class QueryPathFilter {
        let options: FileSearchOptions
        let excluded: [String]
        let ignoresFile: (String, String) -> Bool
        let ignoresDirectory: (String, String) -> Bool
        let pathAllowed: ((String, Bool) -> Bool)?
        let isCancelled: () -> Bool
        init(options: FileSearchOptions, excluded: [String], pathAllowed: ((String, Bool) -> Bool)?, isCancelled: @escaping () -> Bool) {
            self.options = options; self.excluded = excluded; self.pathAllowed = pathAllowed
            ignoresFile = FileSearchRules.pathFilter(options.ignorePatterns)
            ignoresDirectory = FileSearchRules.pathFilter(options.ignorePatterns, directory: true)
            self.isCancelled = isCancelled
        }
        func allows(_ path: String, directory: Bool, owner: String) -> Bool {
            guard !isCancelled(), options.includeHidden || !path.split(separator: "/").contains(where: { $0.hasPrefix(".") }),
                  !excluded.contains(where: { FileSearchLocation.contains(path, in: $0) }) else { return false }
            let url = URL(fileURLWithPath: path, isDirectory: directory)
            guard !(directory ? ignoresDirectory : ignoresFile)(path, url.lastPathComponent) else { return false }
            // The host supplies its full scoped policy, including ignore files and
            // restored directories. SQL ownership remains independent of path aliases.
            if let pathAllowed { return pathAllowed(path, directory) }
            var parent = url.deletingLastPathComponent()
            while parent.path != owner && parent.path != "/" {
                guard !isCancelled(), !ignoresDirectory(parent.path, parent.lastPathComponent) else { return false }
                parent.deleteLastPathComponent()
            }
            return true
        }
    }
    /// Writer-confined, aggregate-only counters; never retain paths or contents.
    public struct WriteDiagnostics: Equatable {
        public var metadataChecks: UInt64 = 0
        public var metadataWrites: UInt64 = 0
        public var metadataSkips: UInt64 = 0
        public var seenWrites: UInt64 = 0
        public var contentWrites: UInt64 = 0
        public var contentSkips: UInt64 = 0
        public var contentDeferrals: UInt64 = 0
        public var transactions: UInt64 = 0
        public var subtreeReconcileSteps: UInt64 = 0
    }
    public private(set) var writeDiagnostics = WriteDiagnostics()
    private var db: OpaquePointer?
    // Cache text candidates only. Scope and filesystem policy still apply to every result.
    private struct ShortQueryCandidates {
        let term: String
        let roots: [String]
        let externalVolumes: Bool
        let version: Int64
        let changes: Int64
        let ids: [Int64]
    }
    private var recentShortQuery: ShortQueryCandidates?
    private var contentStatements: [String: OpaquePointer] = [:]
    private var transientSeenEpoch: String?
    private var activeRecoveryScan: UUID?
    private var activeVolumeRecoveryScans: [String: UUID] = [:]
    public let url: URL
    public init(url: URL) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { sqlite3_close(db); throw FileIndexError.database }
        do {
            try exec("PRAGMA busy_timeout=3000")
            let s = try statement("PRAGMA user_version"); let version = sqlite3_step(s) == SQLITE_ROW ? sqlite3_column_int(s, 0) : 0; sqlite3_finalize(s)
            guard version <= 3 else { throw FileIndexError.newerSchema }
            try exec("""
                PRAGMA journal_mode=WAL;
                CREATE TABLE IF NOT EXISTS files(path TEXT PRIMARY KEY,name TEXT NOT NULL,body TEXT NOT NULL DEFAULT '',root TEXT NOT NULL,volume TEXT NOT NULL,modified REAL NOT NULL,directory INTEGER NOT NULL,symlink INTEGER NOT NULL,external INTEGER NOT NULL DEFAULT 0,epoch TEXT NOT NULL);
                CREATE INDEX IF NOT EXISTS files_root ON files(root);
                CREATE INDEX IF NOT EXISTS files_name_search ON files(root,name,modified,path,external);
                CREATE INDEX IF NOT EXISTS files_recent_body ON files(modified DESC,path) WHERE body<>'';
                CREATE VIRTUAL TABLE IF NOT EXISTS file_fts USING fts5(name,body,content='files',content_rowid='rowid',tokenize='trigram');
                CREATE TRIGGER IF NOT EXISTS file_ai AFTER INSERT ON files BEGIN INSERT INTO file_fts(rowid,name,body) VALUES(new.rowid,new.name,new.body); END;
                CREATE TRIGGER IF NOT EXISTS file_ad AFTER DELETE ON files BEGIN INSERT INTO file_fts(file_fts,rowid,name,body) VALUES('delete',old.rowid,old.name,old.body); END;

                CREATE TABLE IF NOT EXISTS file_content_queue(path TEXT PRIMARY KEY,token TEXT NOT NULL,root TEXT NOT NULL,modified REAL NOT NULL,ready REAL NOT NULL DEFAULT 0);
                CREATE INDEX IF NOT EXISTS file_content_ready ON file_content_queue(ready);
                CREATE TABLE IF NOT EXISTS file_verified_body(path TEXT PRIMARY KEY,root TEXT NOT NULL,proof TEXT NOT NULL) WITHOUT ROWID;
                CREATE TRIGGER IF NOT EXISTS file_verified_body_delete AFTER DELETE ON files
                    BEGIN DELETE FROM file_verified_body WHERE path=old.path; END;
                CREATE TRIGGER IF NOT EXISTS file_verified_body_change
                    AFTER UPDATE OF path,root,volume,modified,directory,symlink,external,body ON files
                    WHEN old.path IS NOT new.path OR old.root IS NOT new.root OR old.volume IS NOT new.volume
                      OR old.modified IS NOT new.modified OR old.directory IS NOT new.directory
                      OR old.symlink IS NOT new.symlink OR old.external IS NOT new.external OR old.body IS NOT new.body
                    BEGIN DELETE FROM file_verified_body WHERE path=old.path; END;
                CREATE TRIGGER IF NOT EXISTS file_content_delete AFTER DELETE ON files BEGIN DELETE FROM file_content_queue WHERE path=old.path; END;
                CREATE TABLE IF NOT EXISTS file_recovery(id INTEGER PRIMARY KEY CHECK(id=1),state TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS file_volume_recovery(root TEXT PRIMARY KEY,state TEXT NOT NULL);


                """)
            let triggerQuery = try statement("SELECT sql FROM sqlite_master WHERE type='trigger' AND name='file_au'")
            let existingTrigger = sqlite3_step(triggerQuery) == SQLITE_ROW ? text(triggerQuery, 0) : ""
            sqlite3_finalize(triggerQuery)
            if !existingTrigger.contains("WHEN old.name IS NOT new.name OR old.body IS NOT new.body") {
                try transaction {
                    try exec("DROP TRIGGER IF EXISTS file_au")
                    try exec("CREATE TRIGGER file_au AFTER UPDATE OF name,body ON files WHEN old.name IS NOT new.name OR old.body IS NOT new.body BEGIN INSERT INTO file_fts(file_fts,rowid,name,body) VALUES('delete',old.rowid,old.name,old.body); INSERT INTO file_fts(rowid,name,body) VALUES(new.rowid,new.name,new.body); END;")
                }
            }
            if version < 2 {
                try transaction {
                    // Another connection may have migrated while BEGIN waited.
                    let current = try statement("PRAGMA user_version")
                    let migrated = sqlite3_step(current) == SQLITE_ROW && sqlite3_column_int(current, 0) >= 2
                    sqlite3_finalize(current)
                    if migrated { return }
                    try exec("CREATE TABLE file_seen(path TEXT PRIMARY KEY,epoch TEXT NOT NULL)")
                    try exec("INSERT INTO file_seen SELECT path,epoch FROM files")
                    try exec("CREATE TRIGGER file_seen_delete AFTER DELETE ON files BEGIN DELETE FROM file_seen WHERE path=old.path; END")
                    try exec("PRAGMA user_version=2")
                }
            }
            if version < 3 {
                try transaction {
                    let q = try statement("PRAGMA table_info(file_content_queue)")
                    var columns = Set<String>()
                    while sqlite3_step(q) == SQLITE_ROW { columns.insert(text(q, 1)) }
                    sqlite3_finalize(q)
                    if !columns.contains("attempts") { try exec("ALTER TABLE file_content_queue ADD COLUMN attempts INTEGER NOT NULL DEFAULT 0") }
                    if !columns.contains("failure") { try exec("ALTER TABLE file_content_queue ADD COLUMN failure TEXT NOT NULL DEFAULT ''") }
                    if !columns.contains("revision") { try exec("ALTER TABLE file_content_queue ADD COLUMN revision INTEGER NOT NULL DEFAULT 0") }
                    try exec("PRAGMA user_version=3")
                }
            }
            try prepareContentProof()
            try prepareStatistics()
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch { sqlite3_close(db); db = nil; throw error }
    }
    deinit { contentStatements.values.forEach { sqlite3_finalize($0) }; sqlite3_close(db) }
    public func releaseCachedPages() { sqlite3_db_release_memory(db) }
    /// Only the writer temporarily coalesces checkpoints during a full
    /// filename rebuild. Durability and ordinary incremental commits stay
    /// unchanged; the threshold is soft when a reader holds an old snapshot.
    public func beginFilenameBulkWrite() -> Int32? {
        guard let query = try? statement("PRAGMA wal_autocheckpoint") else { return nil }
        defer { sqlite3_finalize(query) }
        guard sqlite3_step(query) == SQLITE_ROW else { return nil }
        let previous = sqlite3_column_int(query, 0)
        let bulkPages: Int32 = 4096
        guard previous > 0, previous < bulkPages,
              sqlite3_wal_autocheckpoint(db, bulkPages) == SQLITE_OK else { return nil }
        return previous
    }

    public func endFilenameBulkWrite(restoring pages: Int32) {
        guard sqlite3_wal_autocheckpoint(db, pages) == SQLITE_OK else { return }
        // Reclaim what can be checkpointed now without waiting for readers.
        // Any remaining pages go through the restored automatic policy.
        sqlite3_wal_checkpoint_v2(db, "main", SQLITE_CHECKPOINT_PASSIVE, nil, nil)
    }

    private func exec(_ sql: String) throws { guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw FileIndexError.database } }
    private func statement(_ sql: String, _ values: [String] = []) throws -> OpaquePointer {
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else { throw FileIndexError.database }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index,value) in values.enumerated() { guard value.withCString({ sqlite3_bind_text(s, Int32(index+1), $0, Int32(value.utf8.count), transient) }) == SQLITE_OK else { sqlite3_finalize(s); throw FileIndexError.database } }
        return s
    }
    private func write(_ sql: String, _ values: [String] = []) throws { let s = try statement(sql, values); defer { sqlite3_finalize(s) }; guard sqlite3_step(s) == SQLITE_DONE else { throw FileIndexError.database } }
    // Only the fixed content-queue writes use this bounded statement cache.
    // Clear bindings after each use so cached plans never retain body strings.
    private func writeContent(_ sql: String, _ values: [String]) throws {
        let s: OpaquePointer
        if let cached = contentStatements[sql] { s = cached }
        else {
            if contentStatements.count == 7, let key = contentStatements.keys.first, let old = contentStatements.removeValue(forKey: key) { sqlite3_finalize(old) }
            s = try statement(sql); contentStatements[sql] = s
        }
        defer { sqlite3_reset(s); sqlite3_clear_bindings(s) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            guard value.withCString({ sqlite3_bind_text(s, Int32(index + 1), $0, Int32(value.utf8.count), transient) }) == SQLITE_OK else { throw FileIndexError.database }
        }
        guard sqlite3_step(s) == SQLITE_DONE else { throw FileIndexError.database }
    }
    private func text(_ s: OpaquePointer, _ i: Int32) -> String { sqlite3_column_text(s,i).map { String(cString: $0) } ?? "" }
    /// Filename scans never prepare content proofs or enqueue extraction.
    public func stageFilename(_ record: FileIndexRecord, root: String, epoch: String, force: Bool = false) throws {
        if !force, try touchUnchanged(record, root: root, epoch: epoch, contentSearch: false) { return }
        try put(record, root: root, epoch: epoch)
        writeDiagnostics.metadataWrites &+= 1
    }

    public func put(_ record: FileIndexRecord, body: String = "", root: String, epoch: String) throws {
        try putRecord(record, body: body, root: root, epoch: epoch, preservingBody: false)
    }
    private func putRecord(_ record: FileIndexRecord, body: String = "", root: String, epoch: String, preservingBody: Bool) throws {
        try savepoint {
            try write("INSERT INTO files(path,name,body,root,volume,modified,directory,symlink,external,epoch) VALUES(?,?,?,?,?,?,?,?,?,?) ON CONFLICT(path) DO UPDATE SET name=excluded.name,body=CASE WHEN ? THEN files.body ELSE excluded.body END,root=excluded.root,volume=excluded.volume,modified=excluded.modified,directory=excluded.directory,symlink=excluded.symlink,external=excluded.external,epoch=excluded.epoch WHERE files.name IS NOT excluded.name OR files.body IS NOT CASE WHEN ? THEN files.body ELSE excluded.body END OR files.root IS NOT excluded.root OR files.volume IS NOT excluded.volume OR files.modified IS NOT excluded.modified OR files.directory IS NOT excluded.directory OR files.symlink IS NOT excluded.symlink OR files.external IS NOT excluded.external OR files.epoch IS NOT excluded.epoch",[record.path,FileSearchRules.fold(record.name),FileSearchRules.fold(body),root,record.volume,String(record.modified),record.directory ? "1":"0",record.symlink ? "1":"0",record.external ? "1":"0",epoch,preservingBody ? "1":"0",preservingBody ? "1":"0"])
            try markSeen(path: record.path, epoch: epoch)
        }
    }
    private func savepoint(_ body: () throws -> Void) throws {
        let previous = writeDiagnostics
        try exec("SAVEPOINT metadata_seen")
        do { try body(); try exec("RELEASE metadata_seen") }
        catch {
            try? exec("ROLLBACK TO metadata_seen"); try? exec("RELEASE metadata_seen")
            writeDiagnostics = previous
            throw error
        }
    }
    /// Full scans only need their membership marks on this writer connection.
    /// A compact SQLite TEMP table participates in transaction rollback without
    /// touching the durable WAL. No marker is used to resume a cancelled scan.
    public func prepareTransientSeen(epoch: String) throws {
        guard transientSeenEpoch != epoch else { return }
        try exec("DROP TRIGGER IF EXISTS temp.scan_seen_delete; DROP TABLE IF EXISTS temp.scan_seen")
        transientSeenEpoch = nil
        try exec("""
            CREATE TEMP TABLE scan_seen(id INTEGER PRIMARY KEY);
            CREATE TEMP TRIGGER scan_seen_delete AFTER DELETE ON main.files
            BEGIN DELETE FROM scan_seen WHERE id=old.rowid; END;
            """)
        transientSeenEpoch = epoch
    }

    public func discardTransientSeen(epoch: String) throws {
        guard transientSeenEpoch == epoch else { return }
        try exec("DROP TRIGGER temp.scan_seen_delete; DROP TABLE temp.scan_seen")
        transientSeenEpoch = nil
    }

    private static let durableUnseen = "NOT EXISTS(SELECT 1 FROM file_seen WHERE file_seen.path=files.path AND file_seen.epoch=?)"
    private static let transientUnseen = "NOT EXISTS(SELECT 1 FROM temp.scan_seen WHERE id=files.rowid)"
    private func unseenPredicate(epoch: String) -> String {
        transientSeenEpoch == epoch ? Self.transientUnseen : Self.durableUnseen
    }

    private func markSeen(path: String, epoch: String) throws {
        if transientSeenEpoch == epoch {
            try write("INSERT OR IGNORE INTO temp.scan_seen(id) SELECT rowid FROM files WHERE path=?", [path])
            return
        }
        try write("INSERT INTO file_seen(path,epoch) VALUES(?,?) ON CONFLICT(path) DO UPDATE SET epoch=excluded.epoch WHERE file_seen.epoch IS NOT excluded.epoch", [path,epoch])
        if sqlite3_changes(db) > 0 { writeDiagnostics.seenWrites &+= 1 }
    }
    public func touchUnchanged(_ record: FileIndexRecord, root: String, epoch: String, contentSearch: Bool) throws -> Bool {
        writeDiagnostics.metadataChecks &+= 1
        let values = [record.path, String(record.modified), record.directory ? "1":"0",
                      record.symlink ? "1":"0", contentSearch ? "c:%":"n:%"]
        let query = try statement("SELECT root,volume,external FROM files WHERE path=? AND modified=? AND directory=? AND symlink=? AND epoch LIKE ?", values)
        let status = sqlite3_step(query)
        if status == SQLITE_DONE { sqlite3_finalize(query); return false }
        guard status == SQLITE_ROW else { sqlite3_finalize(query); throw FileIndexError.database }
        let changed = text(query, 0) != root || text(query, 1) != record.volume
            || sqlite3_column_int(query, 2) != (record.external ? 1 : 0)
        sqlite3_finalize(query)
        if changed {
            try savepoint {
                try write("UPDATE files SET root=?,volume=?,external=? WHERE path=?", [root,record.volume,record.external ? "1":"0",record.path])
                try markSeen(path: record.path, epoch: epoch)
                writeDiagnostics.metadataWrites &+= 1
            }
        } else {
            try markSeen(path: record.path, epoch: epoch)
            writeDiagnostics.metadataSkips &+= 1
        }
        return true
    }
    private func prepareContentProof() throws {
        // Migrate the old owner trigger and certificate column in a single
        // write transaction, including concurrent legacy database opens.
        try transaction {
            let s = try statement("SELECT 1 FROM pragma_table_info('file_content_queue') WHERE name='proof'")
            let status = sqlite3_step(s)
            sqlite3_finalize(s)
            guard status == SQLITE_ROW || status == SQLITE_DONE else { throw FileIndexError.database }
            if status == SQLITE_DONE {
                try exec("ALTER TABLE file_content_queue ADD COLUMN proof TEXT")
            }
            let owner = try statement("SELECT 1 FROM sqlite_schema WHERE type='trigger' AND name='file_content_owner_generation'")
            let ownerStatus = sqlite3_step(owner)
            sqlite3_finalize(owner)
            guard ownerStatus == SQLITE_ROW || ownerStatus == SQLITE_DONE else { throw FileIndexError.database }
            if ownerStatus == SQLITE_DONE {
                try exec("""
                    CREATE TRIGGER file_content_owner_generation AFTER UPDATE OF root ON files WHEN old.root<>new.root BEGIN
                        UPDATE file_content_queue SET root=new.root,token=lower(hex(randomblob(16))),ready=0,proof=NULL WHERE path=new.path;
                    END;
                    """)
            }
            // Idempotently use a separate trigger for schema 3. Owner UUIDs
            // still change on v1/v2 migrations and old readers cannot make
            // a previous owner's revision or proof valid again.
            try exec("""
                CREATE TRIGGER IF NOT EXISTS file_content_owner_retry_reset AFTER UPDATE OF root ON files WHEN old.root<>new.root BEGIN
                    UPDATE file_content_queue SET attempts=0,failure='',revision=revision+1 WHERE path=new.path;
                END;
                CREATE INDEX IF NOT EXISTS file_content_certified_ready ON file_content_queue(ready) WHERE proof IS NOT NULL;
                """)
            // Also remove a legacy trigger recreated by an older build.
            let legacy = try statement("SELECT 1 FROM sqlite_schema WHERE type='trigger' AND name='file_content_owner'")
            let legacyStatus = sqlite3_step(legacy)
            sqlite3_finalize(legacy)
            guard legacyStatus == SQLITE_ROW || legacyStatus == SQLITE_DONE else { throw FileIndexError.database }
            if legacyStatus == SQLITE_ROW { try exec("DROP TRIGGER file_content_owner") }
        }
    }

    public struct ContentJob: Sendable {
        public let path: String, token: String, root: String
        public let modified: Double
        public let revision: Int64
        let proof: FileContentReader.Proof?
    }

    /// Indexed metadata read before a worker attempts descriptor certification.
    /// Common unchanged completed rows need no filesystem work.
    public func needsContentProof(_ record: FileIndexRecord, root: String, contentSearch: Bool, force: Bool = false) throws -> Bool {
        guard contentSearch, !record.directory, !record.symlink, FileContentReader.supports(record.path) else { return false }
        if force { return true }
        let s = try statement("""
            SELECT EXISTS(SELECT 1 FROM file_content_queue WHERE path=?) OR NOT EXISTS(
                SELECT 1 FROM files WHERE path=? AND modified=? AND directory=0 AND symlink=0 AND epoch LIKE 'c:%')
            """, [record.path, record.path, String(record.modified)])
        defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_ROW else { throw FileIndexError.database }
        return sqlite3_column_int(s, 0) != 0
    }

    /// Explicit local extraction only. Normal file discovery uses stageFilename.
    public func stageMetadata(_ record: FileIndexRecord, root: String, epoch: String,
                              contentSearch: Bool, force: Bool = false, revalidateUnchangedBody: Bool = false,
                              wakeFromEvent: Bool = false, certification: FileContentReader.Session? = nil, allowCertification: Bool = true,
                              isCancelled: () -> Bool = { false }) throws {
        let needsProof = try allowCertification && needsContentProof(record, root: root, contentSearch: contentSearch,
                                                                         force: force || revalidateUnchangedBody)
        let candidate = needsProof && revalidateUnchangedBody && !force
            ? try verifiedBodyProof(path: record.path, root: root) : nil
        let proof = needsProof ? (certification ?? FileContentReader.Session()).certify(
            path: record.path, owner: root, modified: record.modified, reuseCandidate: candidate, cancelled: isCancelled) : nil
        try stagePreparedMetadata(record, root: root, epoch: epoch, contentSearch: contentSearch, force: force,
                                  revalidateUnchangedBody: revalidateUnchangedBody,
                                  wakeFromEvent: wakeFromEvent, proof: proof, isCancelled: isCancelled)
    }

    /// Invalidating a prior body is independent of rewriting unchanged
    /// metadata: the queue hides old body matches until verification commits.
    public func stagePreparedMetadata(_ record: FileIndexRecord, root: String, epoch: String,
                                      contentSearch: Bool, force: Bool = false, revalidateUnchangedBody: Bool = false,
                                      wakeFromEvent: Bool = false,
                                      proof: FileContentReader.Proof?, isCancelled: () -> Bool = { false }) throws {
        if isCancelled() { throw CancellationError() }
        let needsBody = contentSearch && !record.directory && !record.symlink && FileContentReader.supports(record.path)
        try savepoint {
            let touched = !force ? try touchUnchanged(record, root: root, epoch: epoch, contentSearch: contentSearch) : false
            if !touched {
                try putRecord(record, root: root, epoch: epoch, preservingBody: needsBody)
                writeDiagnostics.metadataWrites &+= 1
            }
            if needsBody {
                if touched {
                    let q = try statement("SELECT proof,ready FROM file_content_queue WHERE path=?", [record.path])
                    let status = sqlite3_step(q)
                    let old = status == SQLITE_ROW ? Self.decodeProof(text(q, 0)) : nil
                    let waiting = status == SQLITE_ROW && sqlite3_column_double(q, 1) < 0
                    sqlite3_finalize(q)
                    guard status == SQLITE_ROW || status == SQLITE_DONE else { throw FileIndexError.database }
                    if status == SQLITE_DONE {
                        if !revalidateUnchangedBody { return }
                        if let proof, proof.accessibleForReuse, try verifiedBodyProof(path: record.path, root: root) == proof { return }
                    }
                    if status == SQLITE_ROW && old == proof {
                        if wakeFromEvent, waiting {
                            try writeContent("UPDATE file_content_queue SET ready=0,attempts=0,failure='',revision=revision+1 WHERE path=? AND root=?",
                                             [record.path,root])
                        }
                        return
                    }
                }
                let encoded = try proof.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) } ?? ""
                try writeContent("""
                    INSERT INTO file_content_queue(path,token,root,modified,ready,proof,attempts,failure,revision)
                    VALUES(?,?,?,?,0,NULLIF(?,''),0,'',0)
                    ON CONFLICT(path) DO UPDATE SET token=excluded.token,root=excluded.root,modified=excluded.modified,
                        ready=0,proof=excluded.proof,attempts=0,failure='',revision=0
                    """, [record.path, UUID().uuidString, root, String(record.modified), encoded])
            } else if !touched { try writeContent("DELETE FROM file_content_queue WHERE path=?", [record.path]) }
        }
    }

    public func verifiedBodyProof(path: String, root: String) throws -> FileContentReader.Proof? {
        let query = try statement("SELECT proof FROM file_verified_body WHERE path=? AND root=?", [path, root])
        defer { sqlite3_finalize(query) }
        let status = sqlite3_step(query)
        guard status == SQLITE_ROW || status == SQLITE_DONE else { throw FileIndexError.database }
        return status == SQLITE_ROW ? Self.decodeProof(text(query, 0)) : nil
    }

    private static func decodeProof(_ text: String) -> FileContentReader.Proof? {
        guard !text.isEmpty else { return nil }
        return try? JSONDecoder().decode(FileContentReader.Proof.self, from: Data(text.utf8))
    }

    public func nextContentJob(now: Date = Date()) throws -> ContentJob? {
        try nextContentJobs(limit: 1, now: now).first
    }

    /// Default reads stay small; callers may explicitly request a larger bounded commit batch.
    public func nextContentJobs(limit: Int = FileContentPacing.readLimit, now: Date = Date(), certifiedOnly: Bool = false) throws -> [ContentJob] {
        let certified = certifiedOnly ? " AND proof IS NOT NULL" : ""
        let s = try statement("SELECT path,token,root,modified,revision,proof FROM file_content_queue WHERE ready>=0 AND ready<=?" + certified + " ORDER BY ready,rowid LIMIT ?", [String(now.timeIntervalSince1970), String(max(1, min(FileContentPacing.commitLimit, limit)))])
        defer { sqlite3_finalize(s) }
        var jobs: [ContentJob] = []
        while true {
            let status = sqlite3_step(s)
            if status == SQLITE_DONE { return jobs }
            guard status == SQLITE_ROW else { throw FileIndexError.database }
            jobs.append(ContentJob(path: text(s, 0), token: text(s, 1), root: text(s, 2), modified: sqlite3_column_double(s, 3), revision: sqlite3_column_int64(s, 4), proof: Self.decodeProof(text(s, 5))))
        }
    }

    public func nextContentRetry(certifiedOnly: Bool = false) throws -> Date? {
        let s = try statement("SELECT ready FROM file_content_queue WHERE ready>=0" + (certifiedOnly ? " AND proof IS NOT NULL" : "") + " ORDER BY ready LIMIT 1")
        defer { sqlite3_finalize(s) }
        let status = sqlite3_step(s)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw FileIndexError.database }
        return Date(timeIntervalSince1970: sqlite3_column_double(s, 0))
    }

    /// Permission recovery is not a generic retry. Keep the current proof,
    /// token and owner, and fence any in-flight result with a new revision.
    public func wakePermissionContent(under directory: String, ownedBy root: String) throws -> Bool {
        guard FileSearchLocation.contains(directory, in: root) else { return false }
        let lower = directory == "/" ? "/" : directory + "/"
        let upper = String(lower.dropLast()) + "0"
        try writeContent("""
            UPDATE file_content_queue
            SET ready=0, attempts=0, failure='', revision=revision+1
            WHERE path>=? AND path<? AND root=? AND failure='permission' AND ready<0 AND proof IS NOT NULL
            """, [lower, upper, root])
        return sqlite3_changes(db) > 0
    }

    public enum ContentFailure: String, Sendable { case transient, permission, missing, changed, unsafePath, exhausted, cancelled }
    public func hasEventDeferredContent() throws -> Bool {
        let q = try statement("SELECT 1 FROM file_content_queue WHERE ready<0 LIMIT 1")
        defer { sqlite3_finalize(q) }
        let status = sqlite3_step(q)
        guard status == SQLITE_ROW || status == SQLITE_DONE else { throw FileIndexError.database }
        return status == SQLITE_ROW
    }
    public struct ContentUpdate: Sendable {
        public let job: ContentJob
        public let body: String?
        public let failure: ContentFailure
        fileprivate let verifiedRead: Bool
        var requiresCommitVerification: Bool { verifiedRead }
        public init(job: ContentJob, body: String?, failure: ContentFailure = .transient, parkUntilScan: Bool = false) {
            self.job = job; self.body = body; self.failure = parkUntilScan ? .unsafePath : failure
            self.verifiedRead = false
        }
        public init(job: ContentJob, result: FileContentReader.ReadResult) {
            self.job = job; self.body = result.body; self.failure = .transient
            if case .verified = result { self.verifiedRead = true } else { self.verifiedRead = false }
        }
    }

    @discardableResult public func completeContent(_ job: ContentJob, body: String, isCancelled: () -> Bool = { false }) throws -> Bool {
        try applyContent([.init(job: job, body: body)], isCancelled: isCancelled)
    }

    /// One bounded batch shares a WAL commit; extraction has already finished.
    @discardableResult public func applyContent(_ updates: [ContentUpdate], isCancelled: () -> Bool = { false }) throws -> Bool {
        precondition(updates.count <= FileContentPacing.commitLimit)
        var applied = false
        try transaction {
            for update in updates {
                if isCancelled() { throw CancellationError() }
                let job = update.job
                if let body = update.body {
                    let foldedBody = FileSearchRules.fold(body)
                    let pathKey = [job.path, job.root, String(job.modified)]
                    try writeContent("""
                        UPDATE files SET body=? WHERE path=? AND root=? AND modified=? AND directory=0 AND symlink=0
                          AND epoch LIKE 'c:%' AND body IS NOT ? AND EXISTS(
                            SELECT 1 FROM file_content_queue WHERE path=? AND token=? AND root=? AND modified=? AND revision=? AND ready>=0)
                        """, [foldedBody] + pathKey + [foldedBody] + Self.contentKey(job))
                    let wroteBody = sqlite3_changes(db) > 0
                    if wroteBody { writeDiagnostics.contentWrites &+= 1 }
                    else { writeDiagnostics.contentSkips &+= 1 }
                    try writeContent("""
                        DELETE FROM file_content_queue WHERE path=? AND token=? AND root=? AND modified=? AND revision=? AND ready>=0 AND EXISTS(
                            SELECT 1 FROM files WHERE path=? AND root=? AND modified=? AND directory=0 AND symlink=0 AND epoch LIKE 'c:%')
                        """, Self.contentKey(job) + pathKey)
                    if sqlite3_changes(db) > 0 {
                        // Equal verified results become visible without FTS churn.
                        // A verified zero-length result still represents a byte
                        // read; cloud or oversized files skipped earlier do not.
                        if let proof = job.proof, update.verifiedRead {
                            let encoder = JSONEncoder()
                            encoder.outputFormatting = .sortedKeys
                            let encoded = String(decoding: try encoder.encode(proof), as: UTF8.self)
                            try writeContent("""
                                INSERT INTO file_verified_body(path,root,proof) VALUES(?,?,?)
                                ON CONFLICT(path) DO UPDATE SET root=excluded.root,proof=excluded.proof
                                WHERE file_verified_body.root IS NOT excluded.root OR file_verified_body.proof IS NOT excluded.proof
                                """, [job.path, job.root, encoded])
                        } else {
                            try writeContent("DELETE FROM file_verified_body WHERE path=?", [job.path])
                        }
                        applied = applied || wroteBody || !foldedBody.isEmpty
                    } else {
                        try failContent(job, reason: .changed)
                    }
                } else if update.failure != .cancelled { try failContent(job, reason: update.failure) }
            }
            if isCancelled() { throw CancellationError() }
        }
        return applied
    }

    /// Persist one timed retry. Permission waits for a qualifying event;
    /// exhausted/changed/unproved jobs also lose their certificate.
    public func failContent(_ job: ContentJob, reason: ContentFailure, now: Date = Date(), jitter: Double = Double.random(in: 0.9...1.1)) throws {
        guard reason != .cancelled else { return }
        let attempts = "CASE WHEN attempts<2 THEN attempts+1 ELSE attempts END"
        let delay = String(now.addingTimeInterval(60 * min(1.1,max(0.9,jitter))).timeIntervalSince1970)
        let transient = reason == .transient ? "1" : "0"
        let dropProof = reason == .transient || reason == .permission ? "0" : "1"
        try writeContent("""
            UPDATE file_content_queue SET ready=CASE WHEN ? AND attempts=0 THEN ? ELSE -1 END,
                failure=CASE WHEN ? AND attempts>0 THEN 'exhausted' ELSE ? END,
                token=CASE WHEN ? OR (? AND attempts>0) THEN lower(hex(randomblob(16))) ELSE token END,
                proof=CASE WHEN ? OR (? AND attempts>0) THEN NULL ELSE proof END,
                attempts=\(attempts), revision=revision+1
            WHERE path=? AND token=? AND root=? AND modified=? AND revision=? AND ready>=0
            """, [transient, delay, transient, reason.rawValue, dropProof, transient, dropProof, transient] + Self.contentKey(job))
        if sqlite3_changes(db) > 0 { writeDiagnostics.contentDeferrals &+= 1 }
    }

    private static func contentKey(_ job: ContentJob) -> [String] {
        [job.path,job.token,job.root,String(job.modified),String(job.revision)]
    }
    public func deferContent(_ job: ContentJob, until date: Date) throws {
        try writeContent("UPDATE file_content_queue SET ready=? WHERE path=? AND token=? AND root=? AND modified=? AND revision=? AND ready>=0",
                         [String(date.timeIntervalSince1970)] + Self.contentKey(job))
        if sqlite3_changes(db) > 0 { writeDiagnostics.contentDeferrals &+= 1 }
    }

    public func transaction(_ body: () throws -> Void) throws {
        let previous = writeDiagnostics
        try exec("BEGIN IMMEDIATE")
        do { try body(); try exec("COMMIT"); writeDiagnostics.transactions &+= 1 }
        catch { try? exec("ROLLBACK"); writeDiagnostics = previous; throw error }
    }
    public func removeUnseen(root: String, epoch: String) throws {
        try write("DELETE FROM files WHERE root=? AND " + unseenPredicate(epoch: epoch),
                  transientSeenEpoch == epoch ? [root] : [root, epoch])
    }
    /// Metadata-only directory reconciliation must retain all descendants.
    public func removeUnseenEntry(root: String, path: String, epoch: String) throws {
        try write("DELETE FROM files WHERE path=? AND root=? AND " + unseenPredicate(epoch: epoch),
                  transientSeenEpoch == epoch ? [path, root] : [path, root, epoch])
    }
    static let subtreeReconcileSQL = subtreeReconcilePrefix + durableUnseen + ")"
    private static let subtreeReconcilePrefix = "DELETE FROM files WHERE rowid IN (SELECT rowid FROM files NOT INDEXED WHERE rowid IN (SELECT rowid FROM files WHERE path=? UNION ALL SELECT rowid FROM files WHERE path>=? AND path<?) AND root=? AND "
    /// Limit reconciliation to the changed entry and its descendants.
    public func removeUnseen(root: String, subtree: String, epoch: String) throws {
        let lower = subtree + "/"
        let upper = subtree + "0" // The next byte after the slash, under SQLite's binary collation.
        // Keep ownership/epoch filtering inside the row-ID selection. An outer
        // root predicate makes SQLite prefer a whole-root covering-index walk.
        // NOT INDEXED still permits INTEGER PRIMARY KEY lookups, and prevents
        // that same whole-root plan from reappearing inside the selection.
        let q = try statement(Self.subtreeReconcilePrefix + unseenPredicate(epoch: epoch) + ")",
                              transientSeenEpoch == epoch ? [subtree, lower, upper, root] : [subtree, lower, upper, root, epoch])
        defer { sqlite3_finalize(q) }
        guard sqlite3_step(q) == SQLITE_DONE else { throw FileIndexError.database }
        writeDiagnostics.subtreeReconcileSteps &+= UInt64(sqlite3_stmt_status(q, SQLITE_STMTSTATUS_VM_STEP, 0))
    }
    /// Reconcile completed areas while retaining the last known rows below
    /// unreadable paths. Fetch bounded metadata batches, never file bodies.
    public func removeUnseen(root: String, subtree: String? = nil, epoch: String, preserving: Set<String>) throws {
        if preserving.isEmpty {
            if let subtree { try removeUnseen(root: root, subtree: subtree, epoch: epoch) }
            else { try removeUnseen(root: root, epoch: epoch) }
            return
        }
        var cursor: Int64 = 0
        while true {
            let candidates: String
            let values: [String]
            if let subtree {
                candidates = "rowid IN (SELECT rowid FROM files WHERE path=? UNION ALL SELECT rowid FROM files WHERE path>=? AND path<?) AND "
                values = [subtree, subtree + "/", subtree + "0", String(cursor), root]
            } else {
                candidates = ""
                values = [String(cursor), root]
            }
            let s = try statement("SELECT rowid,path FROM files NOT INDEXED WHERE " + candidates + "rowid>? AND root=? AND " + unseenPredicate(epoch: epoch) + " ORDER BY rowid LIMIT 512", transientSeenEpoch == epoch ? values : values + [epoch])
            var rows: [(Int64, String)] = []
            var status = sqlite3_step(s)
            while status == SQLITE_ROW {
                rows.append((sqlite3_column_int64(s, 0), text(s, 1)))
                status = sqlite3_step(s)
            }
            sqlite3_finalize(s)
            guard status == SQLITE_DONE else { throw FileIndexError.database }
            guard let last = rows.last else { return }
            cursor = last.0
            let ids = rows.compactMap { id, path -> String? in
                // Indexed paths are absolute and normalized. Checking their
                // ancestors is lexical and must never query a slow filesystem.
                var ancestor = path[...]
                while true {
                    if preserving.contains(String(ancestor)) { return nil }
                    guard ancestor != "/", let slash = ancestor.lastIndex(of: "/") else { break }
                    ancestor = slash == ancestor.startIndex ? ancestor[...slash] : ancestor[..<slash]
                }
                return String(id)
            }
            if !ids.isEmpty {
                try write("DELETE FROM files WHERE rowid IN (" + Array(repeating: "?", count: ids.count).joined(separator: ",") + ")", ids)
            }
        }
    }
    public func removeScope(_ root: String) throws {
        try transaction {
            try invalidateVolumeRecovery(root: root)
            try write("DELETE FROM files WHERE root=?", [root])
        }
    }
    public func removeUnavailableVolumes() throws {
        let s = try statement("SELECT DISTINCT volume FROM files"); var volumes: [String] = []
        while sqlite3_step(s) == SQLITE_ROW { volumes.append(text(s,0)) }; sqlite3_finalize(s)
        for volume in volumes where !FileManager.default.fileExists(atPath:volume) { try write("DELETE FROM files WHERE volume=?",[volume]) }
    }
    public func clearBodies() throws {
        // Clearing a body invalidates its extraction state even if the file has not changed.
        try transaction {
            try exec("UPDATE files SET body='',epoch='n:' || substr(epoch,3) WHERE body<>'' OR path IN (SELECT path FROM file_content_queue); DELETE FROM file_content_queue; DELETE FROM file_verified_body")
        }
    }
    public func clear() throws {
        try transaction {
            try invalidateRecoveryPoint()
            activeVolumeRecoveryScans.removeAll()
            try exec("DELETE FROM file_volume_recovery; DELETE FROM files; DELETE FROM file_seen; DELETE FROM file_content_queue")
        }
        try exec("PRAGMA wal_checkpoint(TRUNCATE); VACUUM;")
    }
    private func prepareStatistics() throws {
        // Initialize older indexes once. The immediate transaction serializes
        // concurrent reader/writer opens and keeps the snapshot and triggers atomic.
        try transaction {
            try exec("CREATE TABLE IF NOT EXISTS file_counts(id INTEGER PRIMARY KEY CHECK(id=1),entries INTEGER NOT NULL,files INTEGER NOT NULL,directories INTEGER NOT NULL,symlinks INTEGER NOT NULL)")
            let existing = try statement("SELECT 1 FROM file_counts WHERE id=1")
            let status = sqlite3_step(existing)
            sqlite3_finalize(existing)
            guard status == SQLITE_ROW || status == SQLITE_DONE else { throw FileIndexError.database }
            if status == SQLITE_DONE {
                try exec("INSERT INTO file_counts SELECT 1,count(*),coalesce(sum(directory=0 AND symlink=0),0),coalesce(sum(directory),0),coalesce(sum(symlink),0) FROM files")
            }
            let triggers = try statement("""
                SELECT count(*) FROM sqlite_master WHERE type='trigger' AND name IN
                ('file_recovery_files_insert','file_recovery_files_structural_update','file_recovery_files_delete')
                """)
            let triggerStatus = sqlite3_step(triggers)
            let protected = triggerStatus == SQLITE_ROW && sqlite3_column_int(triggers, 0) == 3
            sqlite3_finalize(triggers)
            guard triggerStatus == SQLITE_ROW else { throw FileIndexError.database }
            if !protected {
                // An older writer could have changed rows before the triggers existed.
                // Preserve its rows but require a new recovery baseline once.
                try invalidateRecoveryPoint()
                try exec("""
                    CREATE TRIGGER IF NOT EXISTS file_recovery_files_insert AFTER INSERT ON files
                        WHEN EXISTS(SELECT 1 FROM file_recovery WHERE id=1) BEGIN DELETE FROM file_recovery WHERE id=1; END;
                    DROP TRIGGER IF EXISTS file_recovery_files_update;
                    CREATE TRIGGER IF NOT EXISTS file_recovery_files_structural_update AFTER UPDATE ON files
                        WHEN (old.rowid IS NOT new.rowid OR old.path IS NOT new.path OR old.name IS NOT new.name OR
                              old.root IS NOT new.root OR old.volume IS NOT new.volume OR old.modified IS NOT new.modified OR
                              old.directory IS NOT new.directory OR old.symlink IS NOT new.symlink OR
                              old.external IS NOT new.external OR old.epoch IS NOT new.epoch)
                              AND EXISTS(SELECT 1 FROM file_recovery WHERE id=1)
                        BEGIN DELETE FROM file_recovery WHERE id=1; END;
                    CREATE TRIGGER IF NOT EXISTS file_recovery_files_delete AFTER DELETE ON files
                        WHEN EXISTS(SELECT 1 FROM file_recovery WHERE id=1) BEGIN DELETE FROM file_recovery WHERE id=1; END;
                    """)
            }
            if protected {
                let legacy = try statement("SELECT 1 FROM sqlite_schema WHERE type='trigger' AND name='file_recovery_files_update'")
                let legacyStatus = sqlite3_step(legacy)
                sqlite3_finalize(legacy)
                guard legacyStatus == SQLITE_ROW || legacyStatus == SQLITE_DONE else { throw FileIndexError.database }
                if legacyStatus == SQLITE_ROW { try exec("DROP TRIGGER file_recovery_files_update") }
            }
            // Every mutation participates in the caller's transaction, including
            // changes made by older app builds or another index connection.
            try exec("""
                CREATE TRIGGER IF NOT EXISTS file_counts_insert AFTER INSERT ON files BEGIN
                    UPDATE file_counts SET entries=entries+1,
                        files=files+(new.directory=0 AND new.symlink=0),
                        directories=directories+new.directory,symlinks=symlinks+new.symlink WHERE id=1;
                END;
                CREATE TRIGGER IF NOT EXISTS file_counts_delete AFTER DELETE ON files BEGIN
                    UPDATE file_counts SET entries=entries-1,
                        files=files-(old.directory=0 AND old.symlink=0),
                        directories=directories-old.directory,symlinks=symlinks-old.symlink WHERE id=1;
                END;
                CREATE TRIGGER IF NOT EXISTS file_counts_update AFTER UPDATE OF directory,symlink ON files
                    WHEN old.directory<>new.directory OR old.symlink<>new.symlink BEGIN
                    UPDATE file_counts SET files=files+(new.directory=0 AND new.symlink=0)-(old.directory=0 AND old.symlink=0),
                        directories=directories+new.directory-old.directory,
                        symlinks=symlinks+new.symlink-old.symlink WHERE id=1;
                END;
                """)
        }
    }

    public struct RecoveryPoint: Codable, Equatable, Sendable {
        public let eventID: UInt64
        public let configuration: String
        public let retryPaths: Set<String>
        public let historyDomain: UUID?
        public init(eventID: UInt64, configuration: String, retryPaths: Set<String> = [], historyDomain: UUID? = nil) {
            self.eventID = eventID
            self.configuration = configuration
            self.retryPaths = retryPaths
            self.historyDomain = historyDomain
        }
        private enum CodingKeys: String, CodingKey { case eventID, configuration, retryPaths, historyDomain }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            eventID = try c.decode(UInt64.self, forKey: .eventID)
            configuration = try c.decode(String.self, forKey: .configuration)
            retryPaths = try c.decodeIfPresent(Set<String>.self, forKey: .retryPaths) ?? []
            historyDomain = try c.decodeIfPresent(UUID.self, forKey: .historyDomain)
        }
    }

    public func recoveryPoint() throws -> RecoveryPoint? {
        let s = try statement("SELECT state FROM file_recovery WHERE id=1")
        defer { sqlite3_finalize(s) }
        let status = sqlite3_step(s)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw FileIndexError.database }
        return try? JSONDecoder().decode(RecoveryPoint.self, from: Data(text(s, 0).utf8))
    }

    public func saveRecoveryPoint(_ point: RecoveryPoint) throws {
        let state = String(decoding: try JSONEncoder().encode(point), as: UTF8.self)
        try write("INSERT INTO file_recovery(id,state) VALUES(1,?) ON CONFLICT(id) DO UPDATE SET state=excluded.state", [state])
    }

    public func invalidateRecoveryPoint() throws {
        activeRecoveryScan = nil
        try exec("DELETE FROM file_recovery WHERE id=1")
    }

    public struct RecoveryScan {
        fileprivate let id: UUID
        fileprivate let owner: ObjectIdentifier
        fileprivate let dataVersion: Int64
    }

    /// The cursor is absent throughout a scan. A partial scan must still have
    /// the matching complete baseline when it acquires the write lock.
    public func beginRecoveryScan(requiring configurations: Set<String>? = nil, historyDomain: UUID? = nil) throws -> RecoveryScan? {
        var scan: RecoveryScan?
        try transaction {
            if let configurations {
                guard let existing = try recoveryPoint(), existing.historyDomain == historyDomain,
                      configurations.contains(existing.configuration) else { return }
            }
            try invalidateRecoveryPoint()
            scan = .init(id: UUID(), owner: ObjectIdentifier(self), dataVersion: try dataVersion())
        }
        activeRecoveryScan = scan?.id
        return scan
    }

    /// SQLite data_version only compares observations on the same connection,
    /// and only changes for commits by other connections.
    public func completeRecoveryScan(_ scan: RecoveryScan, point: RecoveryPoint,
                                     whileCurrent isCurrent: () -> Bool = { true }) throws -> Bool {
        guard scan.owner == ObjectIdentifier(self), scan.id == activeRecoveryScan else { return false }
        activeRecoveryScan = nil
        var committed = false
        try transaction {
            guard isCurrent() else { return }
            guard try dataVersion() == scan.dataVersion else {
                try invalidateRecoveryPoint()
                return
            }
            guard isCurrent() else { return }
            try saveRecoveryPoint(point)
            committed = true
        }
        return committed
    }

    /// Idle cursor progress may update a matching point, never create one or
    /// overwrite another scan's outstanding repair work.
    public func advanceExistingRecoveryPoint(_ point: RecoveryPoint, compatibleConfiguration: String? = nil,
                                             whileCurrent isCurrent: () -> Bool = { true }) throws -> Bool {
        var matched = false
        try transaction {
            guard isCurrent(), let existing = try recoveryPoint(), existing.retryPaths == point.retryPaths,
                  existing.historyDomain == point.historyDomain,
                  existing.configuration == point.configuration || existing.configuration == compatibleConfiguration,
                  isCurrent() else { return }
            if point.eventID >= existing.eventID, point != existing {
                let state = String(decoding: try JSONEncoder().encode(point), as: UTF8.self)
                try write("UPDATE file_recovery SET state=? WHERE id=1", [state])
            }
            matched = true
        }
        return matched
    }

    public struct VolumeRecoveryRecord: Codable, Equatable, Sendable {
        public let point: FileIndexVolumeHistory.Checkpoint
        public let retryPaths: Set<String>

        public init(point: FileIndexVolumeHistory.Checkpoint, retryPaths: Set<String> = []) {
            self.point = point
            self.retryPaths = retryPaths
        }
    }

    public func volumeRecovery(root: String) throws -> VolumeRecoveryRecord? {
        let s = try statement("SELECT state FROM file_volume_recovery WHERE root=?", [root])
        defer { sqlite3_finalize(s) }
        let status = sqlite3_step(s)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw FileIndexError.database }
        guard let record = try? JSONDecoder().decode(VolumeRecoveryRecord.self, from: Data(text(s, 0).utf8)),
              record.point.identity.path == root else { return nil }
        return record
    }

    private func invalidateVolumeRecovery(root: String) throws {
        activeVolumeRecoveryScans.removeValue(forKey: root)
        try write("DELETE FROM file_volume_recovery WHERE root=?", [root])
    }

    public struct VolumeRecoveryScan {
        fileprivate let root: String
        fileprivate let id: UUID
        fileprivate let owner: ObjectIdentifier
        fileprivate let dataVersion: Int64
        fileprivate let prior: VolumeRecoveryRecord?
    }

    private func prepareVolumeRecoveryProtection() throws {
        try exec("""
                CREATE TRIGGER IF NOT EXISTS file_volume_recovery_insert AFTER INSERT ON files
                    WHEN EXISTS(SELECT 1 FROM file_volume_recovery WHERE root=new.root)
                    BEGIN DELETE FROM file_volume_recovery WHERE root=new.root; END;
                CREATE TRIGGER IF NOT EXISTS file_volume_recovery_update AFTER UPDATE ON files
                    WHEN (old.rowid IS NOT new.rowid OR old.path IS NOT new.path OR old.name IS NOT new.name OR
                          old.root IS NOT new.root OR old.volume IS NOT new.volume OR old.modified IS NOT new.modified OR
                          old.directory IS NOT new.directory OR old.symlink IS NOT new.symlink OR
                          old.external IS NOT new.external OR old.epoch IS NOT new.epoch)
                          AND EXISTS(SELECT 1 FROM file_volume_recovery WHERE root IN (old.root,new.root))
                    BEGIN DELETE FROM file_volume_recovery WHERE root IN (old.root,new.root); END;
                CREATE TRIGGER IF NOT EXISTS file_volume_recovery_delete AFTER DELETE ON files
                    WHEN EXISTS(SELECT 1 FROM file_volume_recovery WHERE root=old.root)
                    BEGIN DELETE FROM file_volume_recovery WHERE root=old.root; END;
                """)
    }

    /// Drop this root's proof on reconciliation or startup recovery. A shallow
    /// live replay can retain its previous *historical* point while doing no
    /// metadata work: the triggers retire it atomically with any actual mutation.
    /// The previous point never covers new work; restart still validates the
    /// anchor and replays device history from that point.
    public func beginVolumeRecovery(root: String, requiring prior: VolumeRecoveryRecord? = nil,
                                    retainingPriorDuringShallowReplay: Bool = false) throws -> VolumeRecoveryScan? {
        guard activeVolumeRecoveryScans[root] == nil else { return nil }
        var scan: VolumeRecoveryScan?
        try transaction {
            if let prior, try volumeRecovery(root: root) != prior { return }
            try prepareVolumeRecoveryProtection()
            if !retainingPriorDuringShallowReplay || prior == nil {
                try invalidateVolumeRecovery(root: root)
            }
            scan = .init(root: root, id: UUID(), owner: ObjectIdentifier(self), dataVersion: try dataVersion(), prior: prior)
        }
        activeVolumeRecoveryScans[root] = scan?.id
        return scan
    }

    public func abandonVolumeRecovery(_ scan: VolumeRecoveryScan) {
        if scan.owner == ObjectIdentifier(self), scan.id == activeVolumeRecoveryScans[scan.root] { activeVolumeRecoveryScans.removeValue(forKey: scan.root) }
    }

    /// A live patch may write an unproved owner, or one already enrolled in
    /// the current reconciliation. Otherwise leave its proof for its own scan.
    public func canApplyLiveVolumePatch(root: String, scan: VolumeRecoveryScan?) throws -> Bool {
        if let scan, scan.root == root, scan.owner == ObjectIdentifier(self),
           activeVolumeRecoveryScans[root] == scan.id { return true }
        let s = try statement("SELECT 1 FROM file_volume_recovery WHERE root=?", [root])
        defer { sqlite3_finalize(s) }
        switch sqlite3_step(s) {
        case SQLITE_ROW: return false
        case SQLITE_DONE: return true
        default: throw FileIndexError.database
        }
    }

    public func indexedOwner(of path: String) throws -> String? {
        let s = try statement("SELECT root FROM files WHERE path=?", [path])
        defer { sqlite3_finalize(s) }
        switch sqlite3_step(s) {
        case SQLITE_ROW: return text(s, 0)
        case SQLITE_DONE: return nil
        default: throw FileIndexError.database
        }
    }

    /// Publish only after the writer finishes the entire scan / replay and its
    /// cleanup. Other connections or a retired generation cannot bless its work.
    public func completeVolumeRecovery(_ scan: VolumeRecoveryScan, record: VolumeRecoveryRecord,
                                       reconciledExclusions: Set<String> = [],
                                       whileCurrent isCurrent: () -> Bool) throws -> Bool {
        guard scan.owner == ObjectIdentifier(self), scan.id == activeVolumeRecoveryScans[scan.root] else { return false }
        defer { activeVolumeRecoveryScans.removeValue(forKey: scan.root) }
        let point = record.point
        guard point.identity.path == scan.root, point.eventID > 0, point.eventID < UInt64.max,
              record.retryPaths.allSatisfy({ FileSearchLocation.contains($0, in: scan.root) }) else { return false }
        if let prior = scan.prior {
            guard prior.point.identity == point.identity, point.eventID >= prior.point.eventID else { return false }
            if prior.point.configuration != point.configuration {
                guard Self.validNativeExclusionTransition(from: prior.point.configuration, to: point.configuration,
                                                          root: scan.root, reconciled: reconciledExclusions)
                else { return false }
            }
        }
        if scan.prior == nil || scan.prior?.point.configuration == point.configuration {
            guard reconciledExclusions.isEmpty else { return false }
        }
        var saved = false
        try transaction {
            guard isCurrent(), try dataVersion() == scan.dataVersion, isCurrent() else { return }
            if !reconciledExclusions.isEmpty {
                let deletionEpoch = UUID().uuidString
                for path in reconciledExclusions.sorted() {
                    guard isCurrent(), path != scan.root, FileSearchLocation.contains(path, in: scan.root) else { throw CancellationError() }
                    try removeUnseen(root: scan.root, subtree: path, epoch: deletionEpoch)
                }
                guard isCurrent() else { throw CancellationError() }
            }
            // Compare the decoded record, not JSON byte order (retry paths are
            // a Set). A metadata mutation may already have retired the old row.
            if try volumeRecovery(root: scan.root) != record {
                let json = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
                try write("INSERT INTO file_volume_recovery(root,state) VALUES(?,?) ON CONFLICT(root) DO UPDATE SET state=excluded.state", [scan.root, json])
            }
            saved = true
        }
        return saved
    }

    /// The native fingerprint is structured. Only an automatic exclusion
    /// change can preserve history, and newly excluded paths in this root must
    /// be purged in the same transaction that publishes the new fingerprint.
    private struct NativeIndexConfiguration: Decodable {
        let version: Int
        let options: FileSearchOptions
        let restored: [String]
        let exclusions: [String]
        let rootIdentities: [String]
    }

    public static func volumeExclusionsToReconcile(from previous: String, to next: String, root: String) -> Set<String>? {
        if previous == next { return [] }
        let decoder = JSONDecoder()
        guard let a = try? decoder.decode(NativeIndexConfiguration.self, from: Data(previous.utf8)),
              let b = try? decoder.decode(NativeIndexConfiguration.self, from: Data(next.utf8)),
              a.version == 2, b.version == 2, a.rootIdentities.isEmpty, b.rootIdentities.isEmpty,
              a.restored == b.restored else { return nil }
        // Old Spotlight builds included the body toggle in filename checkpoints.
        // Only allow migration toward filename-only coverage, never the reverse.
        var previousOptions = a.options
        if !b.options.contentSearch { previousOptions.contentSearch = false }
        guard previousOptions == b.options else { return nil }
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library").path
        func applies(_ path: String) -> Bool {
            FileSearchLocation.contains(root, in: path)
                || FileIndexVolumeHistory.ownsIndexPath(path, root: root, skippedLibrary: library)
        }
        let old = Set(a.exclusions.filter(applies)), new = Set(b.exclusions.filter(applies))
        guard old.isSubset(of: new) else { return nil }
        let added = new.subtracting(old)
        guard added.allSatisfy({ $0 != root && FileSearchLocation.contains($0, in: root) }) else { return nil }
        return added
    }

    private static func validNativeExclusionTransition(from previous: String, to next: String,
                                                       root: String, reconciled: Set<String>) -> Bool {
        volumeExclusionsToReconcile(from: previous, to: next, root: root) == reconciled
    }

    private func dataVersion() throws -> Int64 {
        let s = try statement("PRAGMA data_version")
        defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_ROW else { throw FileIndexError.database }
        return sqlite3_column_int64(s, 0)
    }

    public func stats() throws -> FileIndexStats {
        let s = try statement("SELECT entries,files,directories,symlinks FROM file_counts WHERE id=1"); defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_ROW else { throw FileIndexError.database }
        var result = FileIndexStats(); result.entries = Int(sqlite3_column_int(s,0)); result.files = Int(sqlite3_column_int(s,1)); result.directories = Int(sqlite3_column_int(s,2)); result.symlinks = Int(sqlite3_column_int(s,3))
        result.bytes = [url.path,url.path+"-wal",url.path+"-shm"].reduce(0) { $0 + ((try? FileManager.default.attributesOfItem(atPath: $1)[.size] as? Int) ?? 0) }
        return result
    }
    public func search(_ query: String, options: FileSearchOptions, excluded: [String] = [], limit: Int = 200, within: String? = nil, pathAllowed: ((String, Bool) -> Bool)? = nil, isCancelled: @escaping () -> Bool = { false }) throws -> [SpotlightFile] {
        try searchRanked(query, options: options, excluded: excluded, limit: limit, within: within, pathAllowed: pathAllowed, isCancelled: isCancelled).map(\.file)
    }
    // Body-only hits rank after every matching filename. Stream them in rank order
    // and validate each path before counting it toward either cap.
    private func shortBodyResults(term: String, options: FileSearchOptions, filter: QueryPathFilter,
                                  names: [RankedFile], limit: Int, isCancelled: () -> Bool) throws -> [RankedFile] {
        guard names.count < limit else { return names }
        let versionQuery = try statement("PRAGMA data_version")
        defer { sqlite3_finalize(versionQuery) }
        guard sqlite3_step(versionQuery) == SQLITE_ROW else { throw FileIndexError.database }
        let version = sqlite3_column_int64(versionQuery, 0)
        let changes = sqlite3_total_changes64(db)
        var sql = "SELECT rowid,path,directory,modified,root FROM files "
        var values = [String]()
        let cached = recentShortQuery
        if let cached, cached.term == term, cached.roots == options.roots, cached.externalVolumes == options.externalVolumes,
           cached.version == version, cached.changes == changes {
            guard !cached.ids.isEmpty else { return names }
            sql += "NOT INDEXED WHERE rowid IN (" + cached.ids.map { String($0) }.joined(separator: ",") + ")"
        } else {
            let roots = options.roots.map { _ in "?" }.joined(separator: ",")
            // Bodies and the search term are both folded. instr is literal even for % and _.
            sql += "INDEXED BY files_recent_body WHERE body<>'' AND root IN (" + roots + ")"
                + (options.externalVolumes ? "" : " AND external=0")
                + " AND instr(body,?)>0 AND instr(name,?)=0"
                + " AND NOT EXISTS(SELECT 1 FROM file_content_queue WHERE path=files.path)"
            values = options.roots + [term, term]
        }
        let rows = try statement(sql + " ORDER BY modified DESC,path", values)
        defer { sqlite3_finalize(rows) }
        var ids = [Int64]()
        var results = names
        var lastDate: Double?
        while !isCancelled() {
            let status = sqlite3_step(rows)
            if status == SQLITE_DONE {
                // Only a completely traversed text match set can survive a policy change.
                if ids.count <= 4096 {
                    recentShortQuery = ShortQueryCandidates(term: term, roots: options.roots,
                        externalVolumes: options.externalVolumes, version: version, changes: changes, ids: ids)
                }
                break
            }
            if isCancelled() { return [] }
            guard status == SQLITE_ROW else { throw FileIndexError.database }
            let modified = sqlite3_column_double(rows, 3)
            // Swift path ordering can differ from SQLite for tied timestamps.
            if let lastDate, modified < lastDate { break }
            if ids.count <= 4096 { ids.append(sqlite3_column_int64(rows, 0)) }
            let path = text(rows, 1), directory = sqlite3_column_int(rows, 2) != 0
            guard autoreleasepool(invoking: { filter.allows(path, directory: directory, owner: text(rows, 4)) }) else { continue }
            let url = URL(fileURLWithPath: path, isDirectory: directory)
            let file = SpotlightFile(url: url, name: url.lastPathComponent, modified: Date(timeIntervalSince1970: modified),
                                     isDirectory: directory, matchesContent: true)
            results.append(RankedFile(file: file, score: 0))
            if results.count == limit { lastDate = modified }
            if results.count == 2000 { break }
        }
        return isCancelled() ? [] : Array(results.sorted { $0.precedes($1) }.prefix(limit))
    }

    public func searchRanked(_ query: String, options: FileSearchOptions, excluded: [String] = [], limit: Int = 200, within: String? = nil, pathAllowed: ((String, Bool) -> Bool)? = nil, nameOffset: Int? = nil, nextOffset: ((Int) -> Void)? = nil, onNameMatches: (([RankedFile]) -> Void)? = nil, isCancelled: @escaping () -> Bool = { false }) throws -> [RankedFile] {
        guard !isCancelled() else { return [] }
        let cancellation = QueryCancellation(isCancelled)
        sqlite3_progress_handler(db, 1000, { raw in
            guard let raw else { return 0 }
            return Unmanaged<QueryCancellation>.fromOpaque(raw).takeUnretainedValue().check() ? 1 : 0
        }, Unmanaged.passUnretained(cancellation).toOpaque())
        defer { sqlite3_progress_handler(db, 0, nil, nil); withExtendedLifetime(cancellation) {} }
        let words = FileSearchRules.tokens(query).map(FileSearchRules.fold)
        guard options.enabled, !words.isEmpty, query.count <= 256, !options.roots.isEmpty else { return [] }
        if words.count == 1, words[0].count == 2, options.contentSearch, within == nil,
           sqlite3_get_autocommit(db) != 0 {
            // Share the filename read snapshot with the body cursor without keeping
            // a statement active while rankedSQL registers its SQLite function.
            try exec("BEGIN DEFERRED")
            defer {
                sqlite3_progress_handler(db, 0, nil, nil)
                try? exec("ROLLBACK")
            }
            var nameOptions = options
            nameOptions.contentSearch = false
            let names = try rankedSQL(query, words: words, options: nameOptions, excluded: excluded,
                                      limit: limit, within: nil, pathAllowed: pathAllowed, isCancelled: isCancelled)
            guard !isCancelled() else { return [] }
            onNameMatches?(names)
            let filter = QueryPathFilter(options: options, excluded: excluded, pathAllowed: pathAllowed, isCancelled: isCancelled)
            return try shortBodyResults(term: words[0], options: options, filter: filter, names: names,
                                        limit: max(1, min(200, limit)), isCancelled: isCancelled)
        }
        return try rankedSQL(query, words: words, options: options, excluded: excluded, limit: limit,
                             within: within, pathAllowed: pathAllowed, nameOffset: options.contentSearch ? nil : nameOffset, nextOffset: nextOffset, isCancelled: isCancelled)
    }

    private func rankedSQL(_ query: String, words: [String], options: FileSearchOptions, excluded: [String],
                           limit: Int, within: String?, pathAllowed: ((String, Bool) -> Bool)?,
                           nameOffset: Int? = nil, nextOffset: ((Int) -> Void)? = nil,
                           isCancelled: @escaping () -> Bool) throws -> [RankedFile] {
        var conditions: [String] = []; var values: [String] = []
        var shortContentMatches: [String] = []
        var shortContentValues: [String] = []
        for word in words {
            if word.count >= 3 {
                let phrase = "\"" + word.replacingOccurrences(of: "\"", with: "\"\"") + "\""
                if options.contentSearch {
                    conditions.append("(rowid IN (SELECT rowid FROM file_fts WHERE file_fts MATCH ?) AND (NOT EXISTS(SELECT 1 FROM file_content_queue WHERE path=files.path) OR instr(name,?)>0))")
                    values += [phrase, word]
                } else {
                    conditions.append("rowid IN (SELECT rowid FROM file_fts WHERE file_fts MATCH ?)")
                    values.append("name : " + phrase)
                }
            } else {
                // Names are already folded. Match the literal substring directly.
                if options.contentSearch {
                    let literal = "%" + word.replacingOccurrences(of: "\\", with: "\\\\")
                        .replacingOccurrences(of: "%", with: "\\%")
                        .replacingOccurrences(of: "_", with: "\\_") + "%"
                    shortContentMatches.append("(instr(name, ?) > 0 OR (NOT EXISTS(SELECT 1 FROM file_content_queue WHERE path=files.path) AND body LIKE ? ESCAPE '\\'))")
                    shortContentValues += [word, literal]
                } else {
                    conditions.append("instr(name, ?) > 0")
                    values.append(word)
                }
            }
        }
        if let within {
            guard within.hasPrefix("/"), !within.contains("\0") else { return [] }
            var ranges: [String] = []
            for root in LocalFilePath.indexAliases(within) {
                let lower = root == "/" ? "/" : root + "/", upper = root == "/" ? "0" : root + "0"
                ranges.append("(path=? OR (path>=? AND path<?))"); values += [root, lower, upper]
            }
            conditions.append("(" + ranges.joined(separator: " OR ") + ")")
        }
        // Apply the same policy before accepting rows in either query plan.
        // The context checks paths without opening files, retaining offline rows.
        let pathFilter = QueryPathFilter(options: options, excluded: excluded, pathAllowed: pathAllowed, isCancelled: isCancelled)
        guard sqlite3_create_function_v2(db, "keylane_search_path_allowed", 3, SQLITE_UTF8,
            Unmanaged.passUnretained(pathFilter).toOpaque(), { context, count, arguments in
                guard let context, count == 3, let arguments,
                      let raw = sqlite3_user_data(context), let path = sqlite3_value_text(arguments[0]),
                      let owner = sqlite3_value_text(arguments[2]) else {
                    sqlite3_result_int(context, 0); return
                }
                let filter = Unmanaged<QueryPathFilter>.fromOpaque(raw).takeUnretainedValue()
                let allowed = autoreleasepool {
                    filter.allows(String(cString: path), directory: sqlite3_value_int(arguments[1]) != 0, owner: String(cString: owner))
                }
                sqlite3_result_int(context, allowed ? 1 : 0)
            }, nil, nil, nil) == SQLITE_OK else { throw FileIndexError.database }
        defer {
            sqlite3_create_function_v2(db, "keylane_search_path_allowed", 3, SQLITE_UTF8, nil, nil, nil, nil, nil)
            withExtendedLifetime(pathFilter) {}
        }
        let pathAllowedSQL = "keylane_search_path_allowed(path,directory,root)"
        if options.contentSearch && shortContentMatches.isEmpty {
            conditions.append(pathAllowedSQL + "=1")
        } else if !shortContentMatches.isEmpty {
            // SQLite can reorder AND terms. CASE guarantees that an unmatched
            // short substring never walks ancestors or reads ignore rules.
            // Keep FTS and indexed scope predicates outside this expression.
            conditions.append("(CASE WHEN " + shortContentMatches.joined(separator: " AND ")
                + " THEN " + pathAllowedSQL + " ELSE 0 END)=1")
            values += shortContentValues
        }
        if !options.externalVolumes { conditions.append("external=0") }
        // Root ownership is stored separately from the path: no user text becomes SQL.
        conditions.append("root IN (" + options.roots.map { _ in "?" }.joined(separator: ",") + ")"); values += options.roots
        // Names are already folded in storage. Apply relevance before the candidate cap
        // so an older exact hit cannot be excluded by newer substring or body matches.
        let phrase = FileSearchRules.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        let allNameWords = words.map { _ in "instr(name, ?) > 0" }.joined(separator: " AND ")
        let relevance = "CASE WHEN name=? THEN 0 WHEN instr(name,?)=1 THEN 1 WHEN instr(name,?)>0 THEN 2 WHEN (" + allNameWords + ") THEN 3 ELSE 4 END"
        let rankingValues = [phrase, phrase, phrase] + words
        // Use the covering index only when a name scan is unavoidable. FTS
        // queries should intersect their row IDs with the root index.
        let shortNameScan = !options.contentSearch && words.allSatisfy { $0.count < 3 }
        let searchIndex = shortNameScan ? "files_name_search" : "files_root"
        let source = "files INDEXED BY " + searchIndex
        let target = nameOffset == nil ? max(1, min(200, limit)) : max(1, limit)
        let rank = FileSearchRules.ranker(for: query)
        let ignored = FileSearchRules.pathFilter(options.ignorePatterns)
        let whereSQL = conditions.joined(separator: " AND ")
        // Page offsets count raw SQL candidates, including rejected paths. Never
        // keep a read transaction open while waiting for the next scroll.
        let windowSize = nameOffset == nil ? 256 : target
        var offset = max(0, nameOffset ?? 0)
        var page: [RankedFile] = []
        let tierScores = [1000, 800, 600, 500, 0]
        // Keep the sort bounded even for a very common substring. Fetch the
        // directory bit only for the shortlist so short scans stay covering.
        func read(shortlist: Bool) throws -> [RankedFile]? {
            let sql: String
            if shortlist {
                sql = "SELECT path,modified,(SELECT directory FROM files WHERE rowid=candidate.id),root,tier FROM ("
                    + "SELECT rowid AS id,path,modified,root," + relevance + " AS tier FROM " + source
                    + " WHERE " + whereSQL + " ORDER BY tier,modified DESC,path LIMIT \(windowSize) OFFSET \(offset)) AS candidate"
                    + " ORDER BY tier,modified DESC,path"
            } else {
                let policy = options.contentSearch ? "" : " AND " + pathAllowedSQL + "=1"
                sql = "SELECT path,modified,directory FROM " + source + " WHERE " + whereSQL + policy
                    + " ORDER BY " + relevance + ",modified DESC,path LIMIT 2000"
            }
            let s = try statement(sql, shortlist ? rankingValues + values : values + rankingValues)
            defer { sqlite3_finalize(s) }
            var results: [RankedFile] = []
            var visited = 0
            while true {
                let status = sqlite3_step(s)
                if isCancelled() { return [] }
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW else { throw FileIndexError.database }
                visited += 1
                if nameOffset != nil { offset += 1 }
                let modified = Date(timeIntervalSince1970: sqlite3_column_double(s, 1))
                let directory = sqlite3_column_int(s, 2) != 0
                let raw = text(s, 0)
                let expected = shortlist ? tierScores[Int(sqlite3_column_int(s, 4))] : 0
                if shortlist {
                    // Finish ties using Swift's canonical path ordering, which
                    // can differ from SQLite byte order for Unicode paths.
                    if results.count >= target {
                        let last = results[target - 1]
                        if expected < last.score || (expected == last.score && modified < last.file.modified) {
                            return Array(results.sorted { $0.precedes($1) }.prefix(target))
                        }
                    }
                    guard pathFilter.allows(raw, directory: directory, owner: text(s, 3)) else { continue }
                }
                let url = URL(fileURLWithPath: raw, isDirectory: directory)
                let path = url.path
                guard options.includeHidden || !path.split(separator:"/").contains(where: { $0.hasPrefix(".") }),
                      !excluded.contains(where: { path == $0 || path.hasPrefix($0 + "/") }),
                      !ignored(path,url.lastPathComponent) else { continue }
                let name = url.lastPathComponent
                let score = rank(name)
                if shortlist && nameOffset == nil && score != expected { return nil }
                let file = SpotlightFile(url: url, name: name, modified: modified, isDirectory: directory,
                                         matchesContent: options.contentSearch && score == 0)
                if nameOffset != nil {
                    page.append(RankedFile(file: file, score: score))
                    if page.count == target {
                        nextOffset?(offset)
                        return page
                    }
                } else {
                    results.append(RankedFile(file: file, score: score))
                }
            }
            if nameOffset != nil { return visited == windowSize ? nil : page }
            // Never impose an unfiltered cutoff on denied paths or an open tie.
            if shortlist && visited == windowSize { return nil }
            return Array(results.sorted { $0.precedes($1) }.prefix(target))
        }
        if nameOffset != nil {
            while !isCancelled() {
                if let rows = try read(shortlist: true) { return rows }
            }
            return []
        }
        if !options.contentSearch, let rows = try read(shortlist: true) { return rows }
        return try read(shortlist: false) ?? []
    }
    public static func content(at url: URL) -> String {
        guard let values = try? url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isUbiquitousItemKey,.isSymbolicLinkKey]), values.isRegularFile == true, values.isSymbolicLink != true,
              values.isUbiquitousItem != true, (values.fileSize ?? 0) <= 2_097_152 else { return "" }
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" { return String((PDFDocument(url:url)?.string ?? "").prefix(100_000)) }
        guard ["txt","md","csv","tsv","json","swift","js","ts","py","html","css","xml","yaml","yml","log"].contains(ext),
              let data = try? Data(contentsOf:url), let text = String(data:data,encoding:.utf8) else { return "" }
        return String(text.prefix(100_000))
    }
}

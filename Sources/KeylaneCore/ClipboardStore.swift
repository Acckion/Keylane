import Foundation
import SQLite3
import CryptoKit

public enum ClipKind: String, Codable, CaseIterable { case text, image, files }

public enum ClipboardCategory: String, CaseIterable, Sendable {
    case text, image, files, link, email, color

    public var canEditText: Bool { self != .image && self != .files }

    private static let emailPattern = try! NSRegularExpression(
        pattern: #"[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+(?:\.[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+)*@(?:[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z]{2,}"#
    )

    static func classify(_ text: String, color: ClipboardColor?) -> Self {
        if color != nil { return .color }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if emailURL(in: value) != nil { return .email }
        if webURL(in: value) != nil { return .link }
        return .text
    }

    public static func webURL(in text: String) -> URL? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = value.lowercased()
        guard lower.hasPrefix("https://") || lower.hasPrefix("http://"),
              !value.contains(where: \.isWhitespace),
              let components = URLComponents(string: value), let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil else { return nil }
        return components.url
    }

    public static func emailURL(in text: String) -> URL? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.contains("@"), value.utf8.count <= 254 else { return nil }
        let range = NSRange(value.startIndex..., in: value)
        guard emailPattern.firstMatch(in: value, range: range)?.range == range else { return nil }
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = value
        return components.url
    }
}
public struct ClipFile: Codable, Equatable {
    public let path: String
    public let bookmark: Data?
    public let isSystemTransferReference: Bool?

    public init(path: String, bookmark: Data? = nil, isSystemTransferReference: Bool? = nil) {
        self.path = path
        self.bookmark = bookmark
        self.isSystemTransferReference = isSystemTransferReference
    }
}
public enum ClipImageFormat: String, CaseIterable { case png, gif, jpg, tiff, heic, webp }
public enum ClipContent {
    case text(String), image(Data, format: ClipImageFormat = .png), files([ClipFile])
    public var kind: ClipKind { switch self { case .text: return .text; case .image: return .image; case .files: return .files } }
}
public struct ClipItem: Identifiable, Equatable {
    public let id: String
    public let kind: ClipKind
    public let category: ClipboardCategory
    public let color: ClipboardColor?
    public let webURL: URL?
    public let preview: String
    public let source: String
    public let sourceBundle: String
    public let copiedAt: Date
    public let firstCopiedAt: Date
    public let lastUsedAt: Date
    public let pinned: Bool
    public let copyCount: Int
    public let fileCount: Int
    public let byteCount: Int
    public let assetName: String?
    public let hasOCR: Bool
}
public struct ClipDetail {
    public let item: ClipItem
    public let text: String
    public let files: [ClipFile]
    public let assetURL: URL?
    public let ocrText: String
    public let snapshot: ClipSnapshot?
}

public struct ClipboardOCRCandidate: Sendable {
    public let id: String
    public let copiedAt: Date
    /// Nil for a saved image. A single copied file still needs a type check.
    public let filePath: String?
}
public struct ClipboardLimits {
    public static let unlimitedRetentionDays = 0

    public var maxItems: Int
    public var retentionDays: Int
    public var maxBytes: Int
    public init(maxItems: Int = 500, retentionDays: Int = 30, maxBytes: Int = 256 * 1024 * 1024) {
        self.maxItems = max(1, min(5000, maxItems))
        self.retentionDays = retentionDays == Self.unlimitedRetentionDays ? Self.unlimitedRetentionDays : max(1, min(365, retentionDays))
        self.maxBytes = max(1, maxBytes)
    }
}
public enum ClipboardError: LocalizedError {
    case database, newerSchema, oversized, pinnedLimit, storageFull, missingAttachment, unsupportedTransferredFile, transferredFileReadDenied, unavailableText, duplicateText
    public var errorDescription: String? {
        switch self {
        case .database: return "剪贴板资料库操作失败，请检查储存空间。"
        case .newerSchema: return "剪贴板资料由更新版本创建，当前版本无法读取。"
        case .oversized: return "内容过大：文字限1MB，图片限16MB，文件引用限128项，所有格式合计32MB。"
        case .pinnedLimit: return "最多可置顶100条记录。"
        case .storageFull: return "剪贴板空间已满，请清理部分记录或取消置顶。"
        case .missingAttachment: return "历史图片已丢失，无法复制或预览。"
        case .unsupportedTransferredFile: return "通用剪贴板只保存可读取的普通文件。"
        case .transferredFileReadDenied: return "无法读取通用剪贴板文件。"
        case .unavailableText: return "这条文字记录已不可用。"
        case .duplicateText: return "相同文字已在剪贴板历史中。"
        }
    }
}
public enum ClipboardPolicy {
    public static let defaultExcluded: Set<String> = ["com.agilebits.onepassword7", "com.1password.1password", "com.bitwarden.desktop", "com.apple.passwords", "com.apple.keychainaccess"]
    public static func shouldSkip(types: [String], source: String?, frontmost: String?, excluded: Set<String>) -> Bool {
        let ignored: Set<String> = ["org.nspasteboard.concealedtype", "org.nspasteboard.transienttype", "org.nspasteboard.autogeneratedtype", "de.petermaurer.transientpasteboardtype", "com.agilebits.onepassword", "org.keylane.clipboard.replay"]
        let blocked = Set(excluded.map { $0.lowercased() })
        return types.contains { ignored.contains($0.lowercased()) } || [source, frontmost].compactMap { $0?.lowercased() }.contains { blocked.contains($0) }
    }
}

/// A thread-confined SQLite store. The app owns it on a dedicated serial queue.
/// Clipboard history uses a separate database from the shared record store.
public final class ClipboardStore {
    private let syncLock: NSRecursiveLock
    private var db: OpaquePointer?
    public let directory: URL
    public let attachments: URL
    public var limits: ClipboardLimits
    public private(set) var lastMigrationBackupURL: URL?
    public init(directory: URL, limits: ClipboardLimits = .init()) throws {
        let gate = SyncMutationLock.database(directory.appendingPathComponent("clipboard.sqlite")); syncLock = gate; gate.lock(); defer { gate.unlock() }
        self.directory = directory; self.attachments = directory.appendingPathComponent("images", isDirectory: true); self.limits = limits
        try FileManager.default.createDirectory(at: attachments, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let path = directory.appendingPathComponent("clipboard.sqlite").path
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { sqlite3_close(db); throw ClipboardError.database }
        do {
            try registerCategoryFunction()
            let version = try scalar("PRAGMA user_version")
            guard version <= 3 else { throw ClipboardError.newerSchema }
            try exec("PRAGMA journal_mode=WAL; PRAGMA busy_timeout=2000; PRAGMA secure_delete=ON; PRAGMA foreign_keys=ON;")
            if version == 1 || version == 2 { lastMigrationBackupURL = try migrationBackup(version:version) }
            try exec("BEGIN IMMEDIATE")
            try exec("""
                CREATE TABLE IF NOT EXISTS clips(rowid INTEGER PRIMARY KEY, id TEXT UNIQUE NOT NULL, kind TEXT NOT NULL,
                  preview TEXT NOT NULL, payload BLOB NOT NULL, searchable TEXT NOT NULL, ocr TEXT NOT NULL DEFAULT '',
                  asset TEXT, source TEXT NOT NULL, bundle TEXT NOT NULL, created REAL NOT NULL, copied REAL NOT NULL,
                  pinned INTEGER NOT NULL DEFAULT 0, pin_order INTEGER NOT NULL DEFAULT 0, copies INTEGER NOT NULL DEFAULT 1, bytes INTEGER NOT NULL);
                CREATE INDEX IF NOT EXISTS clips_order ON clips(pinned DESC,pin_order,copied DESC);
                CREATE VIRTUAL TABLE IF NOT EXISTS clips_fts USING fts5(searchable,content='clips',content_rowid='rowid',tokenize='trigram');
                CREATE TRIGGER IF NOT EXISTS clips_ai AFTER INSERT ON clips BEGIN INSERT INTO clips_fts(rowid,searchable) VALUES(new.rowid,new.searchable); END;
                CREATE TRIGGER IF NOT EXISTS clips_ad AFTER DELETE ON clips BEGIN INSERT INTO clips_fts(clips_fts,rowid,searchable) VALUES('delete',old.rowid,old.searchable); END;
                CREATE TRIGGER IF NOT EXISTS clips_au AFTER UPDATE OF searchable ON clips BEGIN
                  INSERT INTO clips_fts(clips_fts,rowid,searchable) VALUES('delete',old.rowid,old.searchable);
                  INSERT INTO clips_fts(rowid,searchable) VALUES(new.rowid,new.searchable); END;
                CREATE TABLE IF NOT EXISTS clip_snapshots(clip_id TEXT PRIMARY KEY REFERENCES clips(id) ON DELETE CASCADE, payload BLOB NOT NULL, search_text TEXT NOT NULL DEFAULT '');
                """)
            // Early development builds used version 2 both before and after adding
            // search_text. Inspect the table rather than trusting that version alone.
            if try scalar("SELECT count(*) FROM pragma_table_info('clip_snapshots') WHERE name='search_text'") == 0 {
                try exec("ALTER TABLE clip_snapshots ADD COLUMN search_text TEXT NOT NULL DEFAULT ''")
            }
            if try scalar("SELECT count(*) FROM pragma_table_info('clips') WHERE name='replayed'") == 0 {
                try exec("ALTER TABLE clips ADD COLUMN replayed REAL")
            }
            // The added column is optional and remains readable by older version 3 builds.
            try exec("""
                CREATE INDEX IF NOT EXISTS clips_replay_order
                  ON clips(pinned DESC,pin_order,max(copied,coalesce(replayed,copied)) DESC,id);
                PRAGMA user_version=3;
                COMMIT;
                """)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        } catch { try? exec("ROLLBACK"); sqlite3_close(db); db = nil; throw error }
    }
    private func migrationBackup(version: Int) throws -> URL {
        let folder = directory.appendingPathComponent("migrations/v\(version)-" + UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let target = folder.appendingPathComponent("clipboard.sqlite")
        var destination: OpaquePointer?
        guard sqlite3_open(target.path,&destination) == SQLITE_OK else { sqlite3_close(destination); throw ClipboardError.database }
        defer { sqlite3_close(destination) }
        guard let backup = sqlite3_backup_init(destination,"main",db,"main") else { throw ClipboardError.database }
        let result = sqlite3_backup_step(backup,-1); let finished = sqlite3_backup_finish(backup)
        guard result == SQLITE_DONE, finished == SQLITE_OK else { throw ClipboardError.database }
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:target.path)
        let images = folder.appendingPathComponent("images",isDirectory:true)
        try FileManager.default.createDirectory(at:images,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let statement = try statement("SELECT asset FROM clips WHERE asset IS NOT NULL"); defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            let name = string(statement,0)
            if let source = assetURL(name), let values = try? source.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]), values.isRegularFile == true, values.isSymbolicLink != true {
                try FileManager.default.copyItem(at:source,to:images.appendingPathComponent(name))
            }
        }
        try Data("Complete v\(version) database and owned-image migration backup.\n".utf8).write(to:folder.appendingPathComponent("complete.txt"),options:.atomic)
        return folder
    }
    deinit { sqlite3_close(db) }
    private func registerCategoryFunction() throws {
        // Classify the original, bounded text before LIMIT without rewriting history.
        let status = sqlite3_create_function_v2(db, "clip_text_category", 1, SQLITE_UTF8 | SQLITE_DETERMINISTIC,
                                                nil, { context, _, values in
            guard let input = values?[0], let bytes = sqlite3_value_text(input) else {
                sqlite3_result_null(context)
                return
            }
            let value = String(decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_value_bytes(input))), as: UTF8.self)
            let category = ClipboardCategory.classify(value, color: ClipboardColor(value))
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            category.rawValue.withCString { sqlite3_result_text(context, $0, -1, transient) }
        }, nil, nil, nil)
        guard status == SQLITE_OK else { throw ClipboardError.database }
    }
    private enum Value { case text(String), blob(Data), number(Double), null }
    private func exec(_ sql: String) throws { guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw ClipboardError.database } }
    private func statement(_ sql: String, _ values: [Value] = []) throws -> OpaquePointer {
        var raw: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &raw, nil) == SQLITE_OK, let raw else { throw ClipboardError.database }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let status: Int32
            switch value {
            case .text(let text): status = text.withCString { sqlite3_bind_text(raw, index, $0, Int32(text.utf8.count), transient) }
            case .blob(let data): status = data.withUnsafeBytes { sqlite3_bind_blob(raw, index, $0.baseAddress, Int32($0.count), transient) }
            case .number(let value): status = sqlite3_bind_double(raw, index, value)
            case .null: status = sqlite3_bind_null(raw, index)
            }
            guard status == SQLITE_OK else { sqlite3_finalize(raw); throw ClipboardError.database }
        }
        return raw
    }
    private func write(_ sql: String, _ values: [Value] = []) throws {
        let s = try statement(sql, values); defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_DONE else { throw ClipboardError.database }
    }
    private func scalar(_ sql: String, _ values: [Value] = []) throws -> Int {
        let s = try statement(sql, values); defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_ROW else { throw ClipboardError.database }; return Int(sqlite3_column_int64(s,0))
    }
    private func string(_ s: OpaquePointer, _ i: Int32) -> String { sqlite3_column_text(s,i).map { String(cString: $0) } ?? "" }
    private func blob(_ s: OpaquePointer, _ i: Int32) -> Data {
        let count = Int(sqlite3_column_bytes(s,i)); guard count > 0, let bytes = sqlite3_column_blob(s,i) else { return Data() }
        return Data(bytes: bytes, count: count)
    }
    private static func normalize(_ text: String) -> String { text.folding(options: [.caseInsensitive,.diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")) }
    private static let separatedHan = try! NSRegularExpression(pattern: #"(?<=\p{Han})\s+(?=\p{Han})"#)
    private static func searchableOCR(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        let compact = separatedHan.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        return compact == text ? text : text + " " + compact
    }

    private static func fileSearchTerms(_ files: [ClipFile]) -> String {
        files.map { URL(fileURLWithPath: $0.path).lastPathComponent + " " + $0.path }.joined(separator: "\n")
    }
    private static let shortText = "CASE WHEN kind='text' AND length(payload)<=4096 THEN payload END"
    private static let fileCount = """
        CASE WHEN kind='files' AND json_valid(CAST(payload AS TEXT))
             THEN json_array_length(CAST(payload AS TEXT)) ELSE 0 END
        """
    private static let columns = "id,kind,preview,source,bundle,copied,pinned,copies,bytes,asset,(length(ocr)>0),\(shortText),created,\(fileCount),max(copied,coalesce(replayed,copied))"
    private func item(_ s: OpaquePointer) throws -> ClipItem {
        guard let kind = ClipKind(rawValue: string(s,1)) else { throw ClipboardError.database }
        let text = String(decoding: blob(s,11), as: UTF8.self)
        let color = ClipboardColor(text)
        let category: ClipboardCategory
        switch kind {
        case .text: category = .classify(text, color: color)
        case .image: category = .image
        case .files: category = .files
        }
        return ClipItem(id: string(s,0), kind: kind, category: category, color: color,
                        webURL: category == .link ? ClipboardCategory.webURL(in: text) : nil,
                        preview: string(s,2), source: string(s,3), sourceBundle: string(s,4),
                        copiedAt: Date(timeIntervalSince1970: sqlite3_column_double(s,5)),
                        firstCopiedAt: Date(timeIntervalSince1970: sqlite3_column_double(s,12)),
                        lastUsedAt: Date(timeIntervalSince1970: sqlite3_column_double(s,14)),
                        pinned: sqlite3_column_int(s,6) != 0, copyCount: Int(sqlite3_column_int(s,7)),
                        fileCount: Int(sqlite3_column_int(s,13)),
                        byteCount: Int(sqlite3_column_int64(s,8)),
                        assetName: sqlite3_column_type(s,9) == SQLITE_NULL ? nil : string(s,9), hasOCR: sqlite3_column_int(s,10) != 0)
    }
    private func retainedSearchTerms(id: String, keepOCR: Bool) throws -> String {
        let record = try statement("SELECT preview, ocr FROM clips WHERE id=?", [.text(id)])
        defer { sqlite3_finalize(record) }
        let status = sqlite3_step(record)
        if status == SQLITE_DONE { return "" }
        guard status == SQLITE_ROW else { throw ClipboardError.database }
        let preview = string(record, 0)
        return keepOCR ? preview + " " + Self.searchableOCR(string(record, 1)) : preview
    }

    public func capture(_ content: ClipContent, snapshot: ClipSnapshot? = nil, source: String = "", bundle: String = "", at date: Date = Date()) throws -> String {
        try capture(content, snapshot: snapshot, source: source, bundle: bundle, at: date, ownedFiles: nil, fileBytes: 0)
    }

    public func captureTransferredFiles(_ urls: [URL], source: String) throws -> [ClipFile] {
        do {
            return try saveTransferredFileCopies(urls, source: source)
        } catch ClipboardError.transferredFileReadDenied {
            // A recipient can use the file URL while Continuity retains the file,
            // even when Keylane cannot open the protected system container.
            let files = urls.map { ClipFile(path: $0.path, isSystemTransferReference: true) }
            _ = try capture(.files(files), snapshot: Self.transferredFileSnapshot(files), source: source)
            return files
        }
    }

    public static func isFileReadDenied(_ error: Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == CocoaError.fileReadNoPermission.rawValue {
            return true
        }
        // FileHandle may wrap a read-side EACCES in a Cocoa file-write error.
        let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError
        return [error, underlying].compactMap { $0 }.contains {
            $0.domain == NSPOSIXErrorDomain && ($0.code == Int(EACCES) || $0.code == Int(EPERM))
        }
    }

    private func saveTransferredFileCopies(_ urls: [URL], source: String) throws -> [ClipFile] {
        guard !urls.isEmpty, urls.count <= 128 else { throw ClipboardError.oversized }
        let name = UUID().uuidString
        let folder = transferredFilesURL(name)
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var stored = false
        defer {
            if !stored, (try? scalar("SELECT count(*) FROM clips WHERE asset=?", [.text(name)])) == 0 {
                try? manager.removeItem(at: folder)
            }
        }
        var files: [ClipFile] = []
        var bytes = 0
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        for (index, url) in urls.enumerated() {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let values = try readTransferredFile { try url.resourceValues(forKeys: keys) }
            guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize else {
                throw ClipboardError.unsupportedTransferredFile
            }
            guard size <= limits.maxBytes - bytes else { throw ClipboardError.storageFull }
            let itemFolder = folder.appendingPathComponent(String(index), isDirectory: true)
            try manager.createDirectory(at: itemFolder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let destination = itemFolder.appendingPathComponent(url.lastPathComponent)
            bytes += try writeTransferredFile(from: url, to: destination, limit: limits.maxBytes - bytes)
            files.append(ClipFile(path: destination.path))
        }
        let snapshot = Self.transferredFileSnapshot(files)
        _ = try capture(.files(files), snapshot: snapshot, source: source, bundle: "", at: Date(), ownedFiles: name, fileBytes: bytes)
        stored = true
        return files
    }

    private static func transferredFileSnapshot(_ files: [ClipFile]) -> ClipSnapshot {
        ClipSnapshot(items: files.map { file in
            let url = URL(fileURLWithPath: file.path)
            return ClipSnapshotItem([ClipRepresentation(type: "public.file-url", data: Data(url.absoluteString.utf8))])
        })
    }

    private func readTransferredFile<T>(_ read: () throws -> T) throws -> T {
        do { return try read() }
        catch where Self.isFileReadDenied(error) { throw ClipboardError.transferredFileReadDenied }
    }

    private func writeTransferredFile(from source: URL, to destination: URL, limit: Int) throws -> Int {
        let input = try readTransferredFile { try FileHandle(forReadingFrom: source) }
        defer { try? input.close() }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil,
                                             attributes: [.posixPermissions: 0o600]) else {
            throw ClipboardError.database
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        var bytes = 0
        while let chunk = try readTransferredFile({ try input.read(upToCount: 1_048_576) }), !chunk.isEmpty {
            guard chunk.count <= limit - bytes else { throw ClipboardError.storageFull }
            try output.write(contentsOf: chunk)
            bytes += chunk.count
        }
        try output.synchronize()
        return bytes
    }

    private func transferredFilesURL(_ name: String) -> URL {
        directory.appendingPathComponent("files", isDirectory: true).appendingPathComponent(name, isDirectory: true)
    }

    private func capture(_ content: ClipContent, snapshot: ClipSnapshot?, source: String, bundle: String, at date: Date,
                         ownedFiles: String?, fileBytes: Int, pruneAfter: Bool = true, ownsTransaction: Bool = true) throws -> String {
        syncLock.lock(); defer { syncLock.unlock() }
        let snapshotData = try snapshot?.encoded()
        let payload: Data; let identity: Data; let body: String; var asset = ownedFiles
        switch content {
        case .text(let text):
            payload = Data(text.utf8); identity = payload; body = text
            guard !payload.isEmpty, payload.count <= 1_048_576 else { throw ClipboardError.oversized }
        case .image(let data, _):
            guard !data.isEmpty, data.count <= 16 * 1024 * 1024 else { throw ClipboardError.oversized }
            payload = Data([0]); identity = data; body = "图片"
        case .files(let files):
            guard !files.isEmpty, files.count <= 128 else { throw ClipboardError.oversized }
            payload = try JSONEncoder().encode(files); identity = try JSONEncoder().encode(files.map(\.path)); body = Self.fileSearchTerms(files)
            guard payload.count <= 2_097_152 else { throw ClipboardError.oversized }
        }
        let id = Self.contentID(kind: content.kind, data: identity, snapshot: snapshot)
        var newAsset: URL?
        if case .image(let data, let format) = content {
            asset = id + "." + format.rawValue
            let url = attachments.appendingPathComponent(asset!)
            if !FileManager.default.fileExists(atPath: url.path) { try data.write(to: url, options: .atomic); try FileManager.default.setAttributes([.posixPermissions:0o600], ofItemAtPath:url.path); newAsset = url }
        }
        do {
            if ownsTransaction { try exec("BEGIN IMMEDIATE") }
            let searchable = Self.normalize([body, snapshot?.plainText ?? "", source, try retainedSearchTerms(id: id, keepOCR: content.kind == .image)]
                .joined(separator: " "))
            try write("""
                INSERT INTO clips(id,kind,preview,payload,searchable,asset,source,bundle,created,copied,bytes) VALUES(?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET copied=excluded.copied,source=excluded.source,bundle=excluded.bundle,payload=excluded.payload,copies=clips.copies+1,bytes=excluded.bytes,searchable=excluded.searchable,
                  ocr=CASE WHEN clips.kind='files' THEN '' ELSE clips.ocr END
                """, [.text(id),.text(content.kind.rawValue),.text(String(body.prefix(512))),.blob(payload),.text(searchable),asset.map(Value.text) ?? .null,.text(String(source.prefix(256))),.text(String(bundle.prefix(256))),.number(date.timeIntervalSince1970),.number(date.timeIntervalSince1970),.number(Double(max(identity.count,payload.count) + (snapshotData?.count ?? 0) + fileBytes))])
            if let snapshotData { try write("INSERT INTO clip_snapshots(clip_id,payload,search_text) VALUES(?,?,?) ON CONFLICT(clip_id) DO UPDATE SET payload=excluded.payload,search_text=excluded.search_text",[.text(id),.blob(snapshotData),.text(Self.normalize(snapshot?.plainText ?? ""))]) }
            if ownsTransaction { try exec("COMMIT") }
        } catch { if ownsTransaction { try? exec("ROLLBACK") }; if let newAsset { try? FileManager.default.removeItem(at:newAsset) }; throw error }
        if pruneAfter { try prune(now: date) }
        NotificationCenter.default.post(name: .keylaneSyncSourceChanged, object: nil)
        guard try scalar("SELECT count(*) FROM clips WHERE id=?",[.text(id)]) > 0 else { throw ClipboardError.storageFull }
        return id
    }
    /// Used on an isolated migration copy. Does not capture, prune, or increment usage.
    /// Existing content stays intact unless the preview explicitly chose overwrite.
    @discardableResult public func importText(_ clip: RaycastMigrationData.Clip, overwrite: Bool) throws -> Bool {
        let payload = Data(clip.text.utf8)
        guard !payload.isEmpty, payload.count <= 1_048_576 else { throw ClipboardError.oversized }
        let id = Self.contentID(kind: .text, data: payload, snapshot: nil)
        if try scalar("SELECT count(*) FROM clips WHERE id=?", [.text(id)]) > 0, !overwrite { return false }
        try write("""
            INSERT INTO clips(id,kind,preview,payload,searchable,source,bundle,created,copied,pinned,copies,bytes)
            VALUES(?,'text',?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET preview=excluded.preview,source=excluded.source,bundle=excluded.bundle,
              created=excluded.created,copied=excluded.copied,pinned=max(clips.pinned,excluded.pinned),copies=excluded.copies,searchable=excluded.searchable
            """, [.text(id), .text(String((clip.title.isEmpty ? clip.text : clip.title).prefix(512))), .blob(payload),
                  .text(Self.normalize(clip.text + " " + clip.source)), .text(String(clip.source.prefix(256))), .text(clip.bundle),
                  .number(clip.created.timeIntervalSince1970), .number(clip.updated.timeIntervalSince1970),
                  .number(clip.pinned ? 1 : 0), .number(Double(clip.copyCount)), .number(Double(payload.count))])
        return true
    }
    public func list(query: String = "", kind: ClipKind? = nil, category: ClipboardCategory? = nil, pinnedOnly: Bool = false, limit: Int = 200) throws -> [ClipItem] {
        var conditions: [String] = []; var values: [Value] = []
        let search = Self.normalize(String(query.prefix(256))).trimmingCharacters(in:.whitespacesAndNewlines)
        for token in search.split(whereSeparator: \.isWhitespace).prefix(16).map(String.init) {
            if token.count >= 3 { conditions.append("rowid IN (SELECT rowid FROM clips_fts WHERE clips_fts MATCH ?)"); values.append(.text("\"" + token.replacingOccurrences(of:"\"",with:"\"\"") + "\"")) }
            else { conditions.append("searchable LIKE ? ESCAPE '\\'"); values.append(.text("%" + token.replacingOccurrences(of:"\\",with:"\\\\").replacingOccurrences(of:"%",with:"\\%").replacingOccurrences(of:"_",with:"\\_") + "%")) }
        }
        if let kind { conditions.append("kind=?"); values.append(.text(kind.rawValue)) }
        if let category {
            switch category {
            case .image, .files:
                conditions.append("kind=?")
            case .text, .link, .email, .color:
                conditions.append("kind='text' AND coalesce(clip_text_category(\(Self.shortText)), 'text')=?")
            }
            values.append(.text(category.rawValue))
        }
        if pinnedOnly { conditions.append("pinned=1") }
        let filter = conditions.isEmpty ? "" : " WHERE " + conditions.joined(separator:" AND ")
        let s = try statement("SELECT " + Self.columns + " FROM clips" + filter + " ORDER BY pinned DESC,pin_order,max(copied,coalesce(replayed,copied)) DESC,id LIMIT ?",values + [.number(Double(max(1,min(500,limit))))]); defer { sqlite3_finalize(s) }
        var result: [ClipItem] = []
        while true { let status = sqlite3_step(s); if status == SQLITE_DONE { break }; guard status == SQLITE_ROW else { throw ClipboardError.database }; result.append(try item(s)) }
        return result
    }
    /// Copy order for sequential paste, independent of pins and replay timestamps.
    public func sequentialPasteIDs() throws -> [String] {
        let query = try statement("SELECT id FROM clips ORDER BY copied DESC, id", [])
        defer { sqlite3_finalize(query) }
        var ids: [String] = []
        while true {
            let status = sqlite3_step(query)
            if status == SQLITE_DONE { return ids }
            guard status == SQLITE_ROW else { throw ClipboardError.database }
            ids.append(string(query, 0))
        }
    }
    public func recentText(offset: Int, current: String?) throws -> String? {
        guard (1...5000).contains(offset) else { return nil }
        let skip: Int
        if let current, try textAtCopyOffset(0) != current { skip = offset - 1 }
        else { skip = offset }
        return try textAtCopyOffset(skip)
    }

    private func textAtCopyOffset(_ offset: Int) throws -> String? {
        let statement = try statement("SELECT id FROM clips WHERE kind='text' ORDER BY copied DESC,id LIMIT 1 OFFSET ?",
                                      [.number(Double(offset))])
        defer { sqlite3_finalize(statement) }
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return try detail(id: string(statement, 0))?.text
        case SQLITE_DONE: return nil
        default: throw ClipboardError.database
        }
    }

    public func detail(id: String) throws -> ClipDetail? {
        let s = try statement("SELECT " + Self.columns + ",payload,ocr FROM clips WHERE id=?",[.text(id)]); defer { sqlite3_finalize(s) }
        let status = sqlite3_step(s); if status == SQLITE_DONE { return nil }; guard status == SQLITE_ROW else { throw ClipboardError.database }
        let record = try item(s); let data = blob(s,15)
        let files = record.kind == .files ? try JSONDecoder().decode([ClipFile].self, from:data) : []
        let q = try statement("SELECT payload FROM clip_snapshots WHERE clip_id=?",[.text(id)]); defer { sqlite3_finalize(q) }
        let snapshot = sqlite3_step(q) == SQLITE_ROW ? try PropertyListDecoder().decode(ClipSnapshot.self,from:blob(q,0)) : nil
        return ClipDetail(item:record,text:record.kind == .text ? String(data:data,encoding:.utf8) ?? "" : "", files:files,assetURL:record.assetName.flatMap(assetURL),ocrText:string(s,16),snapshot:snapshot)
    }
    public func assetURL(_ name: String) -> URL? {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 64, parts[0].allSatisfy({ "0123456789abcdef".contains($0) }), ClipImageFormat(rawValue: String(parts[1])) != nil else { return nil }
        return attachments.appendingPathComponent(name)
    }
    public func recordReplay(id: String, at date: Date = Date()) throws {
        syncLock.lock(); defer { syncLock.unlock() }
        let timestamp = Value.number(date.timeIntervalSince1970)
        try write("UPDATE clips SET replayed=max(coalesce(replayed,?),?) WHERE id=?",
                  [timestamp, timestamp, .text(id)])
    }

    public func setPinned(id: String, pinned: Bool) throws {
        syncLock.lock(); defer { syncLock.unlock() }
        if pinned, try scalar("SELECT count(*) FROM clips WHERE pinned=1") >= 100 { throw ClipboardError.pinnedLimit }
        let order = pinned ? (try scalar("SELECT coalesce(max(pin_order),0)+1 FROM clips WHERE pinned=1")) : 0
        try write("UPDATE clips SET pinned=?,pin_order=? WHERE id=?",[.number(pinned ? 1:0),.number(Double(order)),.text(id)])
        NotificationCenter.default.post(name: .keylaneSyncSourceChanged, object: nil)
    }
    public func pendingOCR() throws -> [ClipboardOCRCandidate] {
        let query = try statement("""
            SELECT id, copied, CASE kind WHEN 'files' THEN json_extract(CAST(payload AS TEXT), '$[0].path') END
            FROM clips
            WHERE ocr='' AND CASE kind
                WHEN 'image' THEN 1
                WHEN 'files' THEN CASE WHEN json_valid(CAST(payload AS TEXT)) THEN json_array_length(CAST(payload AS TEXT))=1 ELSE 0 END
                ELSE 0 END
            ORDER BY pinned DESC, pin_order, copied DESC, id
            """)
        defer { sqlite3_finalize(query) }
        var result: [ClipboardOCRCandidate] = []
        while true {
            let status = sqlite3_step(query)
            if status == SQLITE_DONE { return result }
            guard status == SQLITE_ROW else { throw ClipboardError.database }
            result.append(.init(id: string(query, 0), copiedAt: Date(timeIntervalSince1970: sqlite3_column_double(query, 1)),
                                filePath: sqlite3_column_type(query, 2) == SQLITE_NULL ? nil : string(query, 2)))
        }
    }

    @discardableResult
    public func setOCR(id: String, text: String, fileCopiedAt: Date? = nil) throws -> Bool {
        syncLock.lock(); defer { syncLock.unlock() }
        let value = String(text.prefix(100_000))
        let record = try statement("SELECT kind, preview, source, payload FROM clips WHERE id=? AND kind IN ('image','files')", [.text(id)])
        defer { sqlite3_finalize(record) }
        let status = sqlite3_step(record)
        if status == SQLITE_DONE { return false }
        guard status == SQLITE_ROW else { throw ClipboardError.database }
        let body: String
        var filter = "id=?"
        var arguments: [Value] = [.text(id)]
        if string(record, 0) == ClipKind.files.rawValue {
            let files = try JSONDecoder().decode([ClipFile].self, from: blob(record, 3))
            guard files.count == 1, let fileCopiedAt else { return false }
            body = Self.fileSearchTerms(files)
            filter += " AND copied=?"
            arguments.append(.number(fileCopiedAt.timeIntervalSince1970))
        } else {
            body = "图片"
        }
        let searchable = Self.normalize([body, string(record, 1), Self.searchableOCR(value), string(record, 2)].joined(separator: " "))
        try write("""
            UPDATE clips SET ocr=?, searchable=? || ' ' ||
                coalesce((SELECT search_text FROM clip_snapshots WHERE clip_id=clips.id),'')
            WHERE \(filter)
            """, [.text(value), .text(searchable)] + arguments)
        return sqlite3_changes(db) > 0
    }
    public func rename(id: String, to name: String) throws {
        syncLock.lock(); defer { syncLock.unlock() }
        guard let record = try detail(id: id) else { return }
        let title = String(name.prefix(512))
        let searchable = [title, record.text, Self.fileSearchTerms(record.files),
                          record.snapshot?.plainText ?? "", record.item.source, Self.searchableOCR(record.ocrText)]
            .joined(separator: " ")
        try write("UPDATE clips SET preview=?, searchable=? WHERE id=?",
                  [.text(title), .text(Self.normalize(searchable)), .text(id)])
        NotificationCenter.default.post(name: .keylaneSyncSourceChanged, object: nil)
    }
    public func replaceText(id: String, with text: String) throws -> String {
        syncLock.lock(); defer { syncLock.unlock() }
        let payload = Data(text.utf8)
        guard !payload.isEmpty, payload.count <= 1_048_576 else { throw ClipboardError.oversized }
        try exec("BEGIN IMMEDIATE")
        do {
            guard let record = try detail(id: id), record.item.category.canEditText else {
                throw ClipboardError.unavailableText
            }
            if Data(record.text.utf8) == payload {
                try exec("COMMIT")
                return id
            }
            let newID = Self.contentID(kind: .text, data: payload, snapshot: nil)
            guard try scalar("SELECT count(*) FROM clips WHERE id=?", [.text(newID)]) == 0 else {
                throw ClipboardError.duplicateText
            }
            let bytes = try scalar("SELECT coalesce(sum(bytes),0) FROM clips")
            guard bytes - record.item.byteCount + payload.count <= limits.maxBytes else {
                throw ClipboardError.storageFull
            }
            let preview = record.item.preview == String(record.text.prefix(512)) ? String(text.prefix(512)) : record.item.preview
            let searchable = Self.normalize([text, preview, record.item.source].joined(separator: " "))
            // Saved text is plain text. A snapshot of the old value would replay stale data.
            try write("DELETE FROM clip_snapshots WHERE clip_id=?", [.text(id)])
            try rememberSyncDeletion(id)
            try write("UPDATE clips SET id=?, preview=?, payload=?, searchable=?, bytes=? WHERE id=?",
                      [.text(newID), .text(preview), .blob(payload), .text(searchable), .number(Double(payload.count)), .text(id)])
            try exec("COMMIT")
            NotificationCenter.default.post(name: .keylaneSyncSourceChanged, object: nil)
            return newID
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    private static func contentID(kind: ClipKind, data: Data, snapshot: ClipSnapshot?) -> String {
        let input = Data((kind.rawValue + ":").utf8) + data + (snapshot?.identitySupplement(kind: kind) ?? Data())
        return SHA256.hash(data: input).map { String(format: "%02x", $0) }.joined()
    }
    public func remove(id: String, syncDeletion: Bool = true) throws {
        syncLock.lock(); defer { syncLock.unlock() }
        let query = try statement("SELECT asset FROM clips WHERE id=?",[.text(id)])
        let status = sqlite3_step(query)
        let asset = status == SQLITE_ROW && sqlite3_column_type(query,0) != SQLITE_NULL ? string(query,0) : nil
        sqlite3_finalize(query)
        guard status == SQLITE_ROW || status == SQLITE_DONE else { throw ClipboardError.database }
        if syncDeletion {
            try exec("BEGIN IMMEDIATE")
            do {
                try rememberSyncDeletion(id)
                try write("DELETE FROM clips WHERE id=?", [.text(id)])
                try exec("COMMIT")
            } catch { try? exec("ROLLBACK"); throw error }
        } else { try write("DELETE FROM clips WHERE id=?", [.text(id)]) }
        if let asset { removeAsset(asset) }
        if syncDeletion { NotificationCenter.default.post(name: .keylaneSyncSourceChanged, object: nil) }
    }

    public func removeRecent(since cutoff: Date, through end: Date) throws {
        try removeEntries(where: " WHERE pinned=0 AND copied>=? AND copied<=?",
                          [.number(cutoff.timeIntervalSince1970), .number(end.timeIntervalSince1970)])
    }

    public func clear(includePinned: Bool) throws {
        try removeEntries(where: includePinned ? "" : " WHERE pinned=0")
        try exec("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    private func removeEntries(where filter: String, _ values: [Value] = []) throws {
        syncLock.lock(); defer { syncLock.unlock() }
        var assets: [String] = []
        try exec("BEGIN IMMEDIATE")
        do {
            try ensureSyncDeletions()
            try write("INSERT OR REPLACE INTO sync_deletions(id,deleted) SELECT id,? FROM clips" + filter, [.number(Date().timeIntervalSince1970)] + values)
            let deletion = try statement("DELETE FROM clips" + filter + " RETURNING asset", values)
            defer { sqlite3_finalize(deletion) }
            var status = sqlite3_step(deletion)
            while status == SQLITE_ROW {
                if sqlite3_column_type(deletion, 0) != SQLITE_NULL { assets.append(string(deletion, 0)) }
                status = sqlite3_step(deletion)
            }
            guard status == SQLITE_DONE else { throw ClipboardError.database }
            try exec("COMMIT")
        } catch { try? exec("ROLLBACK"); throw error }
        for asset in assets { removeAsset(asset) }
        NotificationCenter.default.post(name: .keylaneSyncSourceChanged, object: nil)
    }

    private func removeAsset(_ asset: String) {
        let url = UUID(uuidString: asset) != nil ? transferredFilesURL(asset) : assetURL(asset)
        if let url { try? FileManager.default.removeItem(at: url) }
    }

    public func prune(now: Date = Date()) throws {
        syncLock.lock(); defer { syncLock.unlock() }
        // A NULL cutoff never matches by age. The count and byte limits still apply.
        let cutoff: Value = limits.retentionDays == ClipboardLimits.unlimitedRetentionDays
            ? .null : .number(now.addingTimeInterval(-Double(limits.retentionDays) * 86400).timeIntervalSince1970)
        let pinned = try scalar("SELECT count(*) FROM clips WHERE pinned=1")
        let s = try statement("SELECT id FROM clips WHERE pinned=0 AND (copied < ? OR id IN (SELECT id FROM clips WHERE pinned=0 ORDER BY copied DESC,id LIMIT -1 OFFSET ?))",[cutoff,.number(Double(max(0,limits.maxItems-pinned)))])
        var ids: [String] = []; while sqlite3_step(s) == SQLITE_ROW { ids.append(string(s,0)) }; sqlite3_finalize(s)
        for id in ids { try remove(id:id, syncDeletion: false) }
        var bytes = try scalar("SELECT coalesce(sum(bytes),0) FROM clips")
        if bytes > limits.maxBytes {
            let q = try statement("SELECT id,bytes FROM clips WHERE pinned=0 ORDER BY copied,id")
            var victims: [(String,Int)] = []; while sqlite3_step(q) == SQLITE_ROW { victims.append((string(q,0),Int(sqlite3_column_int64(q,1)))) }; sqlite3_finalize(q)
            for (id,size) in victims where bytes > limits.maxBytes { try remove(id:id, syncDeletion: false); bytes -= size }
        }
    }
    public func migrationBackups() throws -> [URL] {
        let root = directory.appendingPathComponent("migrations",isDirectory:true)
        guard FileManager.default.fileExists(atPath:root.path) else { return [] }
        let values = try root.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw ClipboardError.database }
        return try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey]).filter { url in
            guard ["v1-","v2-"].contains(where:url.lastPathComponent.hasPrefix), UUID(uuidString:String(url.lastPathComponent.dropFirst(3))) != nil,
                  let value = try? url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]), value.isDirectory == true, value.isSymbolicLink != true else { return false }
            return FileManager.default.fileExists(atPath:url.appendingPathComponent("complete.txt").path)
        }
    }
    public func removeMigrationBackups() throws {
        for backup in try migrationBackups() { try FileManager.default.removeItem(at:backup) }
    }
    public func count() throws -> Int { try scalar("SELECT count(*) FROM clips") }
}


/// Portable history content only. Bookmarks, owned transferred-file bytes and permission grants
/// never cross devices. Import never writes the system pasteboard or requests file access.
public struct SyncedClip: Codable {
    public let id: String
    public let kind: ClipKind
    public let text: String
    public let preview: String?
    public let files: [String]
    public let image: Data?
    public let imageFormat: String?
    public let snapshot: ClipSnapshot?
    public let source: String
    public let sourceBundle: String
    public let copied: Date
    public let firstCopied: Date
    public let pinned: Bool
    public let copyCount: Int
    public let ocr: String
}
extension ClipboardStore {
    private func ensureSyncDeletions() throws {
        try exec("CREATE TABLE IF NOT EXISTS sync_deletions(id TEXT PRIMARY KEY, deleted REAL NOT NULL)")
    }
    private func rememberSyncDeletion(_ id: String) throws {
        try ensureSyncDeletions()
        try write("INSERT OR REPLACE INTO sync_deletions(id,deleted) VALUES(?,?)", [.text(id), .number(Date().timeIntervalSince1970)])
    }
    public func syncDeletions() throws -> Set<String> {
        syncLock.lock(); defer { syncLock.unlock() }
        try ensureSyncDeletions()
        let s = try statement("SELECT d.id FROM sync_deletions d LEFT JOIN clips c ON c.id=d.id WHERE c.id IS NULL OR d.deleted>=c.copied")
        defer { sqlite3_finalize(s) }; var result = Set<String>()
        while sqlite3_step(s) == SQLITE_ROW { result.insert(string(s, 0)) }
        return result
    }
    private func syncFingerprint(_ item: ClipItem, ocr: String) -> String {
        let fields = [item.id, String(item.copiedAt.timeIntervalSince1970), String(item.firstCopiedAt.timeIntervalSince1970),
                      String(item.copyCount), String(item.pinned), item.preview, item.source, item.sourceBundle, ocr]
        return SyncHash.digest((try? SyncHash.encode(fields)) ?? Data())
    }
    public func syncFingerprint(id: String) throws -> String? {
        let s = try statement("SELECT " + Self.columns + ",ocr FROM clips WHERE id=?", [.text(id)])
        defer { sqlite3_finalize(s) }
        let status = sqlite3_step(s)
        if status == SQLITE_DONE { return nil }; guard status == SQLITE_ROW else { throw ClipboardError.database }
        return syncFingerprint(try item(s), ocr: string(s, 15))
    }
    public func syncValue(id: String) throws -> Data? {
        guard let detail = try detail(id: id) else { return nil }
        let item = detail.item
        let image = try detail.assetURL.map { url -> Data in
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize, size <= 16 * 1024 * 1024 else { throw ClipboardError.oversized }
            return try Data(contentsOf: url)
        }
        // No bookmarks or original file bytes leave this device. A mixed files snapshot whose
        // identity includes embedded representations cannot be reduced safely and is skipped.
        if item.kind == .files, let snapshot = detail.snapshot, !snapshot.identitySupplement(kind: .files).isEmpty { return nil }
        let entry = SyncedClip(id: item.id, kind: item.kind, text: detail.text, preview: item.preview,
            files: detail.files.map(\.path), image: image, imageFormat: detail.assetURL?.pathExtension,
            snapshot: item.kind == .files ? nil : detail.snapshot, source: item.source, sourceBundle: item.sourceBundle,
            copied: item.copiedAt, firstCopied: item.firstCopiedAt, pinned: item.pinned, copyCount: item.copyCount, ocr: detail.ocrText)
        return try SyncHash.encode(entry)
    }
    public func syncSnapshot() throws -> SyncLocalSnapshot {
        var payloads: [String: SyncPayload] = [:]
        let s = try statement("SELECT " + Self.columns + ",ocr FROM clips ORDER BY id LIMIT 5000")
        defer { sqlite3_finalize(s) }
        while true {
            let status = sqlite3_step(s); if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw ClipboardError.database }
            let item = try item(s)
            if item.kind == .files, let snapshot = try detail(id: item.id)?.snapshot,
               !snapshot.identitySupplement(kind: .files).isEmpty { continue }
            payloads[item.id] = SyncPayload(fingerprint: syncFingerprint(item, ocr: string(s, 15))) { [self] in
                guard let data = try syncValue(id: item.id) else { throw SyncError.unavailable }; return data
            }
        }
        return .init(payloads: payloads, deletions: try syncDeletions(), inferDeletions: false)
    }
    public func applySync(id: String, data: Data?) throws {
        syncLock.lock(); defer { syncLock.unlock() }
        guard let data else {
            let query = try statement("SELECT asset FROM clips WHERE id=?", [.text(id)])
            let status = sqlite3_step(query)
            let asset = status == SQLITE_ROW && sqlite3_column_type(query, 0) != SQLITE_NULL ? string(query, 0) : nil
            sqlite3_finalize(query)
            try write("DELETE FROM clips WHERE id=?", [.text(id)])
            if let asset { removeAsset(asset) }
            return
        }
        let entry = try JSONDecoder().decode(SyncedClip.self, from: data)
        guard entry.id == id, SyncHash.isValid(id), entry.copied.timeIntervalSince1970.isFinite,
              entry.firstCopied.timeIntervalSince1970.isFinite, entry.copyCount > 0,
              entry.ocr.utf8.count <= 1_048_576, (entry.preview?.count ?? 0) <= 512 else { throw SyncError.invalidData }
        if entry.pinned, try detail(id: id)?.item.pinned != true {
            guard try scalar("SELECT count(*) FROM clips WHERE pinned=1") < 100 else { throw ClipboardError.pinnedLimit }
        }
        let content: ClipContent
        switch entry.kind {
        case .text: content = .text(entry.text)
        case .image:
            guard let image = entry.image, let format = entry.imageFormat.flatMap(ClipImageFormat.init(rawValue:)) else { throw SyncError.invalidData }
            content = .image(image, format: format)
        case .files:
            // Wire references carry paths only. A metadata round-trip must not revoke
            // this Mac's existing access grants for the same local record/path.
            let local = try detail(id: id)?.files ?? []
            content = .files(entry.files.map { path in
                local.first(where: { $0.path == path }) ?? ClipFile(path: path)
            })
        }
        // Reuse all capture bounds and content identity checks before importing.
        let identity: Data
        switch content {
        case .text(let text): identity = Data(text.utf8)
        case .image(let image, _): identity = image
        case .files(let files): identity = try JSONEncoder().encode(files.map(\.path))
        }
        guard Self.contentID(kind: entry.kind, data: identity, snapshot: entry.snapshot) == id else { throw SyncError.invalidData }
        try exec("BEGIN IMMEDIATE")
        do {
        let actual = try capture(content, snapshot: entry.snapshot, source: entry.source,
                                 bundle: entry.sourceBundle, at: entry.copied, ownedFiles: nil, fileBytes: 0, pruneAfter: false, ownsTransaction: false)
        guard actual == id else { throw SyncError.invalidData }
        let searchable = Self.normalize([entry.preview ?? "", entry.text, Self.fileSearchTerms(entry.files.map { ClipFile(path: $0) }),
            entry.source, Self.searchableOCR(entry.ocr), entry.snapshot?.plainText ?? ""].joined(separator: " "))
        try write("UPDATE clips SET preview=coalesce(?,preview),searchable=?,created=?,copies=?,pinned=?,ocr=? WHERE id=?", [
            entry.preview.map(Value.text) ?? .null, .text(searchable), .number(entry.firstCopied.timeIntervalSince1970), .number(Double(entry.copyCount)),
            .number(entry.pinned ? 1 : 0), .text(entry.ocr), .text(id)])
        if !entry.ocr.isEmpty { _ = try setOCR(id: id, text: entry.ocr, fileCopiedAt: entry.copied) }
        try exec("COMMIT")
        } catch { try? exec("ROLLBACK"); throw error }
        try prune()
    }
}

import Foundation
import JavaScriptCore
import SQLite3

/// Runs inside the existing signed sandbox. Takes only bytes from the sealed
/// resource projection, never a host filesystem path or a SQLite URI.
enum RuntimeSQLite {
    private enum Failure: Error { case database, statement, limit }
    private static let functions: Set<String> = [
        "abs", "avg", "coalesce", "count", "date", "datetime", "glob", "ifnull", "instr",
        "json_extract", "julianday", "length", "like", "lower", "ltrim", "max", "min", "nullif", "printf",
        "replace", "round", "rtrim", "strftime", "substr", "substring", "sum", "time",
        "total", "trim", "typeof", "unicode", "unixepoch", "upper"
    ]

    static func bind(to api: JSValue, assets: [String: Data]) {
        var remaining = 12
        let query: @convention(block) (JSValue, JSValue) -> String? = { path, statement in
            guard remaining > 0, path.isString, statement.isString, let key = path.toString(),
                  key.utf8.count <= 1025, let sql = statement.toString(), let database = assets[key] else { return nil }
            remaining -= 1
            guard let data = try? select(database, sql) else { return nil }
            return String(decoding: data, as: UTF8.self)
        }
        api.setObject(query, forKeyedSubscript: "querySQLite" as NSString)
    }

    private final class Budget {
        let deadline = ContinuousClock.now + .milliseconds(250)
        var remaining = 500
    }

    static func select(_ data: Data, _ sql: String) throws -> Data {
        guard (512...512 * 1024).contains(data.count), data.starts(with: Data("SQLite format 3\0".utf8)),
              !sql.isEmpty, sql.utf8.count <= 4096, !sql.utf8.contains(0) else { throw Failure.database }
        let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: data.count + 32)
        defer { bytes.deallocate() }
        bytes.initialize(repeating: 0, count: data.count + 32)
        data.copyBytes(to: bytes, count: data.count)
        var handle: OpaquePointer?
        let opened = sqlite3_open_v2(":memory:", &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_MEMORY, nil)
        defer { sqlite3_close(handle) }
        guard opened == SQLITE_OK, let db = handle,
              sqlite3_deserialize(db, "main", bytes, Int64(data.count), Int64(data.count + 32), UInt32(SQLITE_DESERIALIZE_READONLY)) == SQLITE_OK,
              sqlite3_exec(db, "PRAGMA trusted_schema=OFF; PRAGMA temp_store=MEMORY; PRAGMA query_only=ON;", nil, nil, nil) == SQLITE_OK
        else { throw Failure.database }
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 96 * 1024)
        sqlite3_limit(db, SQLITE_LIMIT_SQL_LENGTH, 4096)
        sqlite3_limit(db, SQLITE_LIMIT_COLUMN, 24)
        sqlite3_limit(db, SQLITE_LIMIT_COMPOUND_SELECT, 8)
        sqlite3_limit(db, SQLITE_LIMIT_VDBE_OP, 50_000)
        sqlite3_limit(db, SQLITE_LIMIT_ATTACHED, 0)
        let budget = Budget()
        sqlite3_progress_handler(db, 1000, { pointer in
            guard let pointer else { return 1 }
            let budget = Unmanaged<Budget>.fromOpaque(pointer).takeUnretainedValue()
            budget.remaining -= 1
            return budget.remaining > 0 && ContinuousClock.now < budget.deadline ? 0 : 1
        }, Unmanaged.passUnretained(budget).toOpaque())
        sqlite3_set_authorizer(db, { _, kind, _, second, name, _ in
            switch kind {
            case SQLITE_SELECT, SQLITE_RECURSIVE: return SQLITE_OK
            case SQLITE_READ:
                return name.map { String(cString: $0) == "main" } == true ? SQLITE_OK : SQLITE_DENY
            case SQLITE_FUNCTION:
                return second.map { Self.functions.contains(String(cString: $0).lowercased()) } == true ? SQLITE_OK : SQLITE_DENY
            default: return SQLITE_DENY
            }
        }, nil)
        defer {
            sqlite3_progress_handler(db, 0, nil, nil)
            withExtendedLifetime(budget) {}
        }
        var prepared: OpaquePointer?
        let status = sql.withCString { sql in
            var tail: UnsafePointer<CChar>?
            let code = sqlite3_prepare_v3(db, sql, -1, UInt32(SQLITE_PREPARE_NO_VTAB), &prepared, &tail)
            guard code == SQLITE_OK, let tail,
                  String(cString: tail).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return SQLITE_ERROR
            }
            return code
        }
        defer { sqlite3_finalize(prepared) }
        guard status == SQLITE_OK, let stmt = prepared, sqlite3_stmt_readonly(stmt) != 0 else { throw Failure.statement }
        let columns = sqlite3_column_count(stmt)
        var names: [String] = []
        for index in 0..<columns {
            guard let name = sqlite3_column_name(stmt, index) else { throw Failure.statement }
            let key = String(cString: name)
            guard key.utf8.count <= 128, !names.contains(key) else { throw Failure.statement }
            names.append(key)
        }
        var output = Data([91])
        var count = 0
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW, count < 128, ContinuousClock.now < budget.deadline else { throw Failure.limit }
            var row: [String: Any] = [:]
            for index in 0..<columns {
                let key = names[Int(index)]
                switch sqlite3_column_type(stmt, index) {
                case SQLITE_INTEGER:
                    let n = sqlite3_column_int64(stmt, index)
                    row[key] = (-9_007_199_254_740_991...9_007_199_254_740_991).contains(n) ? n as Any : String(n)
                case SQLITE_FLOAT:
                    let n = sqlite3_column_double(stmt, index)
                    guard n.isFinite else { throw Failure.limit }
                    row[key] = n
                case SQLITE_TEXT:
                    let size = Int(sqlite3_column_bytes(stmt, index))
                    guard size <= 8192, let pointer = sqlite3_column_text(stmt, index) else { throw Failure.limit }
                    row[key] = String(decoding: UnsafeBufferPointer(start: pointer, count: size), as: UTF8.self)
                case SQLITE_BLOB:
                    let size = Int(sqlite3_column_bytes(stmt, index))
                    guard size <= 8192 else { throw Failure.limit }
                    let data = sqlite3_column_blob(stmt, index).map { Data(bytes: $0, count: size) } ?? Data()
                    row[key] = ["$bytes": data.base64EncodedString()]
                default:
                    row[key] = NSNull()
                }
            }
            let encoded = try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
            guard encoded.count + output.count + 2 <= 32 * 1024 else { throw Failure.limit }
            if count > 0 { output.append(44) }
            output.append(encoded)
            count += 1
        }
        output.append(93)
        return output
    }
}

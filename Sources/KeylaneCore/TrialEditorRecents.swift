#if KEYLANE_LOCAL_STORE_TEST
import Foundation
import SQLite3

/// Expose the editor's recent-entry projection only. Never hand the guest a database
/// handle or the rest of the editor profile (which can include credentials).
enum TrialEditorRecents {
    static let capability = "editor.recents.read"
    static let command = "extension:raycast:thomas/visual-studio-code/index"
    static let editors = ["Code", "Code - Insiders", "Cursor", "VSCodium", "Windsurf"]

    static func snapshot(ticket: StoreGuestRunTicket) -> [String: String]? {
        let launch = ticket.launchContext
        guard launch.isLocalTrialCommand, launch.mode == .view, ticket.commandID == command,
              launch.invocation.type == .userInitiated, !launch.invocation.forwarded,
              ticket.allowsEffect(capability), case .text(let editor) = launch.ordinaryPreferences["build"],
              editors.contains(editor) else { return nil }
        let relative = "Library/Application Support/\(editor)/User/globalStorage/"
        let home = FileManager.default.homeDirectoryForCurrentUser
        let database = home.appendingPathComponent(relative + "state.vscdb")
        guard database.resolvingSymlinksInPath().path == database.path,
              let snapshot = read(database), ticket.allowsEffect(capability) else { return nil }
        return ["/" + relative + "storage.json": snapshot]
    }

    static func read(_ database: URL, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> String? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK else { return nil }
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 1_048_576)
        let sql = """
        SELECT value FROM ItemTable WHERE key IN ('recently.opened','history.recentlyOpenedPathsList')
        ORDER BY key = 'recently.opened' DESC LIMIT 1
        """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0),
              let record = try? JSONSerialization.jsonObject(with: Data(bytes: text, count: Int(sqlite3_column_bytes(statement, 0)))) as? [String: Any],
              let entries = record["entries"] as? [[String: Any]] else { return nil }
        var recent: [[String: String]] = []
        var remaining = 12 * 1024
        for entry in entries.prefix(64) {
            guard let key = ["folderUri", "fileUri"].first(where: { entry[$0] is String }),
                  let uri = entry[key] as? String, uri.utf8.count <= 2048, uri.hasPrefix("file:///"),
                  let url = URL(string: uri), url.isFileURL, url.query == nil, url.fragment == nil,
                  !url.path.contains("\0"), !url.path.hasPrefix("/net/"), !url.path.hasPrefix("/Network/"),
                  exists(url.path) else { continue }
            remaining -= uri.utf8.count + 64
            if remaining < 0 { break }
            recent.append([key: uri])
        }
        guard !recent.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: ["backupWorkspaces": ["folders": Array(recent.reversed())]],
                                                      options: .withoutEscapingSlashes) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
#endif

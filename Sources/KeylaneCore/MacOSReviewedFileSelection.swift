import Foundation
import Darwin

/// References for a single visible form visit. Only the native picker may
/// create them. A reference conveys identity, not permission to read or write.
package struct MacOSReviewedFileSelection {
    package struct Reference: Equatable, Sendable {
        package let token: String
        package let displayName: String
    }

    private struct Identity: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t

        init?(_ url: URL) {
            var info = stat()
            guard lstat(url.path, &info) == 0,
                  [S_IFREG, S_IFDIR].contains(info.st_mode & S_IFMT) else { return nil }
            self.init(info)
        }

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
        }
    }

    private struct Selection {
        let file: URL
        let reference: Reference
        let identity: Identity?
    }

    private var fields: [String: [Selection]] = [:]
    private var retired = false

    package init() {}

    /// Replacing a field invalidates every previous reference for that field.
    @discardableResult
    package mutating func replace(field: String, picks: [URL]) -> [Reference]? {
        guard !retired, !field.isEmpty, field.utf8.count <= 96, picks.count <= 16,
              fields[field] != nil || fields.count < 48,
              picks.allSatisfy({ $0.isFileURL && ($0.host == nil || $0.host == "" || $0.host == "localhost")
                  && !$0.lastPathComponent.isEmpty && $0.lastPathComponent != "/" }),
              Set(picks).count == picks.count else { return nil }
        let selected = picks.map { url in
            Selection(file: url, reference: .init(token: "/selection/" + UUID().uuidString,
                                                  displayName: url.lastPathComponent), identity: Identity(url))
        }
        fields[field] = selected
        return selected.map(\.reference)
    }

    /// Resolve only the exact current selection submitted for the same field.
    /// The caller still needs to check scope, lease, and the specific operation.
    package func resolve(field: String, tokens: [String]) -> [URL]? {
        guard !retired else { return nil }
        guard let selection = fields[field] else { return nil }
        guard selection.map({ $0.reference.token }) == tokens else { return nil }
        return selection.map(\.file)
    }

    /// Drop selections for controls removed by a newer form frame.
    package mutating func retainFields(_ current: Set<String>) {
        guard !retired else { return }
        fields = fields.filter { current.contains($0.key) }
    }

    package func resolve(token: String) -> URL? {
        guard !retired else { return nil }
        guard let selection = fields.values.lazy.flatMap({ $0 }).first(where: { $0.reference.token == token }),
              let identity = selection.identity, Identity(selection.file) == identity else { return nil }
        return selection.file
    }

    /// Capture the approved identity now, then open and read off the main thread.
    package func prepareRead(token: String) -> (@Sendable () -> Data?)? {
        prepareBytes(token: token, limit: 8 * 1024, database: false)
    }

    package func prepareSQLite(token: String) -> (@Sendable () -> Data?)? {
        prepareBytes(token: token, limit: 512 * 1024, database: true)
    }

    private func prepareBytes(token: String, limit: Int, database: Bool) -> (@Sendable () -> Data?)? {
        guard !retired,
              let selection = fields.values.lazy.flatMap({ $0 }).first(where: { $0.reference.token == token }),
              let identity = selection.identity else { return nil }
        let path = selection.file.path
        return {
            func noSidecars() -> Bool {
                for suffix in ["-wal", "-journal", "-shm"] {
                    var ignored = stat()
                    guard lstat(path + suffix, &ignored) != 0, errno == ENOENT else { return false }
                }
                return true
            }
            guard !database || noSidecars() else { return nil }
            let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard descriptor >= 0 else { return nil }
            defer { close(descriptor) }
            var info = stat()
            guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  Identity(info) == identity, (0...off_t(limit)).contains(info.st_size) else { return nil }
            var bytes = [UInt8](repeating: 0, count: limit + 1)
            var offset = 0
            while offset <= limit {
                let count = bytes.withUnsafeMutableBytes { buffer in
                    Darwin.read(descriptor, buffer.baseAddress?.advanced(by: offset), buffer.count - offset)
                }
                if count == 0 {
                    if database {
                        var after = stat()
                        guard offset >= 512, offset == info.st_size, fstat(descriptor, &after) == 0,
                              after.st_size == info.st_size,
                              Self.sameTime(info.st_mtimespec, after.st_mtimespec),
                              Self.sameTime(info.st_ctimespec, after.st_ctimespec), noSidecars(),
                              Identity(URL(fileURLWithPath: path)) == identity,
                              bytes.prefix(16).elementsEqual("SQLite format 3\0".utf8),
                              bytes[18] == 1, bytes[19] == 1 else { return nil }
                    }
                    return Data(bytes.prefix(offset))
                }
                guard count > 0 else { return nil }
                offset += count
            }
            return nil
        }
    }

    private static func sameTime(_ a: timespec, _ b: timespec) -> Bool {
        a.tv_sec == b.tv_sec && a.tv_nsec == b.tv_nsec
    }

    static func isToken(_ value: String) -> Bool {
        value.hasPrefix("/selection/") && UUID(uuidString: String(value.dropFirst(11))) != nil
    }

    package mutating func retire() {
        retired = true
        fields.removeAll()
    }
}

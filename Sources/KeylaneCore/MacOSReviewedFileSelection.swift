import Foundation
import Darwin

/// References for a single visible form visit. Only the native picker may
/// create them. A reference conveys identity, not permission to read or write.
package struct MacOSReviewedFileSelection {
    package struct Reference: Equatable, Sendable {
        package let token: String
        package let displayName: String
    }

    /// The host explicitly assigns a guest-visible name to an existing pick.
    /// Neither a real URL nor a token is serialized into the guest.
    package struct DirectoryAlias: Sendable {
        let name: String
        // The caller must check the current lease around this deferred snapshot.
        let hasLinks: Bool
        let loadLinks: @Sendable () -> [String: [String: Double]]?

        fileprivate init(name: String, hasLinks: Bool, loadLinks: @escaping @Sendable () -> [String: [String: Double]]?) {
            self.name = name
            self.hasLinks = hasLinks
            self.loadLinks = loadLinks
        }
    }

    package func directoryAlias(_ name: String, token: String) -> DirectoryAlias? {
        directoryAlias(name, token: token, linkNames: [], authorized: { false })
    }

    /// The caller explicitly approves leaf names and supplies the lifetime of that approval.
    package func directoryAlias(_ name: String, token: String, linkNames: [String],
                                authorized: @escaping @Sendable () -> Bool) -> DirectoryAlias? {
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\"))
        guard linkNames.count <= 16, Set(linkNames).count == linkNames.count,
              linkNames.allSatisfy({ child in
                  !child.isEmpty && child != "." && child != ".."
                      && name.utf8.count + 1 + child.utf8.count <= 1025
                      && !child.unicodeScalars.contains(where: forbidden.contains)
              }) else { return nil }
        guard name.hasPrefix("/"), !name.hasPrefix("//"), name.utf8.count <= 1025,
              !name.contains("\\"), !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              name.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              let root = name.split(separator: "/").first,
              !["assets", "selection", "support"].contains(root.lowercased()),
              let selection = fields.values.lazy.flatMap({ $0 }).first(where: { $0.reference.token == token }),
              let identity = selection.identity, identity.type == S_IFDIR,
              let path = resolve(token: token)?.path else { return nil }
        return DirectoryAlias(name: name, hasLinks: !linkNames.isEmpty) {
            guard !linkNames.isEmpty else { return [:] }
            guard authorized() else { return nil }
            let directory = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard directory >= 0 else { return nil }
            defer { close(directory) }
            var info = stat()
            guard fstat(directory, &info) == 0, Identity(info) == identity else { return nil }

            func milliseconds(_ time: timespec) -> Double {
                Double(time.tv_sec) * 1000 + Double(time.tv_nsec) / 1_000_000
            }
            var snapshot = [String: [String: Double]]()
            for child in linkNames {
                guard authorized(), fstatat(directory, child, &info, AT_SYMLINK_NOFOLLOW) == 0,
                      info.st_mode & S_IFMT == S_IFLNK else { return nil }
                snapshot[name + "/" + child] = [
                    "size": Double(info.st_size), "mode": Double(info.st_mode),
                    "uid": Double(info.st_uid), "gid": Double(info.st_gid),
                    "atimeMs": milliseconds(info.st_atimespec), "mtimeMs": milliseconds(info.st_mtimespec),
                    "ctimeMs": milliseconds(info.st_ctimespec), "birthtimeMs": milliseconds(info.st_birthtimespec)
                ]
            }
            return authorized() ? snapshot : nil
        }
    }

    private struct Identity: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let type: mode_t

        init?(_ url: URL) {
            var info = stat()
            guard lstat(url.path, &info) == 0,
                  [S_IFREG, S_IFDIR].contains(info.st_mode & S_IFMT) else { return nil }
            self.init(info)
        }

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            type = info.st_mode & S_IFMT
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

    /// A cancelled panel (nil) preserves the old references. Only explicit clear uses [].
    package mutating func applyPickerResult(_ picks: [URL]?, field: String,
        options: MacOSReviewedViewSession.FormSnapshot.Field.FilePicker) -> [Reference]? {
        guard let picks, picks.count <= (options.multiple ? 16 : 1) else { return nil }
        var candidate = self
        guard let refs = candidate.replace(field: field, picks: picks),
              let selected = candidate.fields[field],
              selected.allSatisfy({ item in
                  guard let identity = item.identity else { return false }
                  return identity.type == S_IFDIR ? options.directories : options.files
              }) else { return nil }
        self = candidate
        return refs
    }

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

    /// Memory-only selection membership for a lease; does not inspect the filesystem.
    package func containsCurrentToken(_ token: String) -> Bool {
        !retired && fields.values.lazy.flatMap({ $0 }).contains {
            $0.reference.token == token && $0.identity != nil
        }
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
              let identity = selection.identity,
              !database || identity.type == S_IFREG else { return nil }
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

    /// Used by the existing selected-SQLite broker after work is queued.
    /// Verify on the UI actor before the read and again after it completes.
    static func readSQLiteIfCurrent(
        isCurrent: @escaping @MainActor @Sendable () -> Bool,
        isAuthorized: @escaping @Sendable () -> Bool,
        read: @escaping @Sendable () -> Data?
    ) async -> Data? {
        guard !Task.isCancelled, isAuthorized(), await isCurrent(), !Task.isCancelled,
              isAuthorized(), let data = read(), !Task.isCancelled,
              await isCurrent(), !Task.isCancelled, isAuthorized() else { return nil }
        return data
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

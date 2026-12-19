import Darwin
import Foundation
import KeylaneBootstrapWire

/// A disk projection of authenticated assets and the JS support snapshot.
/// The manifest is outside both guest directories. Never enumerate support
/// to infer ownership: another application may have added files there.
struct TrialExtensionDirectories: Sendable {
    let root: URL
    let installationID: UUID

    private var name: String { "trial-" + installationID.uuidString }
    private var base: URL { root.appendingPathComponent(name, isDirectory: true) }
    var assets: URL { base.appendingPathComponent("assets", isDirectory: true) }
    var support: URL { base.appendingPathComponent("support", isDirectory: true) }

    private enum Failure: Error { case invalid, io }
    private static let manifest = "support-index.json"

    func prepare(assets: [String: Data]?, support: [String: Data]?) throws {
        for path in (assets ?? [:]).keys {
            guard Self.safe(path), path.hasPrefix("/assets/"), path.utf8.count <= 1024,
                  !path.contains("\\"), !path.contains("\0"),
                  path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
                    .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { throw Failure.invalid }
        }
        guard SupportFileMap.isValid(support ?? [:]), (support ?? [:]).keys.allSatisfy(Self.safe) else { throw Failure.invalid }
        try withRoot { fd in
            guard let installation = try Directory.child(fd, name, create: true),
                  let resources = try Directory.child(installation.fd, "assets", create: true),
                  let files = try Directory.child(installation.fd, "support", create: true) else { throw Failure.io }
            if let assets {
                try resources.clear()
                try resources.populate(assets)
            }
            guard let support else { return }
            let previous = try installation.readIndex()
            let current = Self.paths(support.keys)
            for path in previous.subtracting(current).sorted(by: >) {
                let components = path.split(separator: "/").dropFirst().map(String.init)
                if let parent = try files.descend(components.dropLast(), create: false), let leaf = components.last {
                    let directory = path.hasSuffix("/")
                    if unlinkat(parent.fd, leaf, directory ? AT_REMOVEDIR : 0) != 0,
                       errno != ENOENT, !(directory && errno == ENOTEMPTY) { throw Failure.io }
                }
            }
            try files.populate(support)
            try installation.write(Self.manifest, JSONEncoder().encode(support.keys.sorted()))
        }
    }

    /// Include implicit parent directories so deletion can prune empty ones.
    // Swift Character splitting may retain a slash joined to a combining mark.
    // Check components at the byte level before handing them to Darwin.
    private static func safe(_ path: String) -> Bool {
        path.split(separator: "/").allSatisfy { !$0.utf8.contains(47) && !$0.utf8.contains(0) && !$0.utf8.contains(92) }
    }

    private static func paths(_ keys: some Sequence<String>) -> Set<String> {
        var paths = Set<String>()
        for key in keys {
            paths.insert(key)
            var parent = "/support/"
            for component in key.split(separator: "/").dropFirst().dropLast() {
                parent += component + "/"
                paths.insert(parent)
            }
        }
        return paths
    }

    func remove() throws {
        try withRoot { fd in
            try Directory.erase(fd, name)
        }
    }

    private static let lock = NSLock()

    private func withRoot(_ action: (Int32) throws -> Void) throws {
        guard root.isFileURL, (root.host ?? "").isEmpty,
              let path = root.absoluteURL.path(percentEncoded: true).removingPercentEncoding,
              path.hasPrefix("/"), !path.utf8.contains(0),
              !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else { throw Failure.invalid }
        // As in RaycastStoreDiskRegistry, the host supplies the parent (which
        // can include macOS /var). Never follow the root or any guest component.
        let fd = open(root.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw Failure.io }
        defer { close(fd) }
        Self.lock.lock()
        defer { Self.lock.unlock() }
        try action(fd)
    }

    private final class Directory {
        let fd: Int32
        init(_ fd: Int32) { self.fd = fd }
        deinit { close(fd) }

        static func child(_ parent: Int32, _ name: String, create: Bool) throws -> Directory? {
            if create && mkdirat(parent, name, 0o700) != 0 && errno != EEXIST { throw Failure.io }
            let descriptor = openat(parent, name, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
            if !create && descriptor < 0 && errno == ENOENT { return nil }
            guard descriptor >= 0 else { throw Failure.io }
            let directory = Directory(descriptor)
            var info = stat()
            guard fstat(descriptor, &info) == 0, info.st_uid == geteuid(),
                  (!create || fchmod(descriptor, 0o700) == 0) else { throw Failure.io }
            return directory
        }

        func descend(_ names: ArraySlice<String>, create: Bool) throws -> Directory? {
            var parent = self
            for name in names {
                guard let next = try Self.child(parent.fd, name, create: create) else { return nil }
                parent = next
            }
            return parent
        }

        func populate(_ snapshot: [String: Data]) throws {
            for (path, data) in snapshot {
                let components = path.split(separator: "/").dropFirst().map(String.init)
                let directory = path.hasSuffix("/")
                guard let parent = try descend(components.dropLast(directory ? 0 : 1), create: true),
                      let leaf = components.last else { throw Failure.invalid }
                if !directory { try parent.write(leaf, data) }
            }
        }

        func write(_ name: String, _ data: Data) throws {
            var info = stat()
            if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
                guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { throw Failure.invalid }
            } else if errno != ENOENT { throw Failure.io }
            let temporary = UUID().uuidString
            let file = openat(fd, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard file >= 0 else { throw Failure.io }
            defer { close(file) }
            do {
                try FileHandle(fileDescriptor: file, closeOnDealloc: false).write(contentsOf: data)
                guard renameat(fd, temporary, fd, name) == 0 else { throw Failure.io }
            } catch {
                unlinkat(fd, temporary, 0)
                throw error
            }
        }

        func readIndex() throws -> Set<String> {
            let file = openat(fd, TrialExtensionDirectories.manifest, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            if file < 0 && errno == ENOENT { return [] }
            guard file >= 0 else { throw Failure.io }
            defer { close(file) }
            var info = stat()
            guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  info.st_size <= 65536 else { throw Failure.invalid }
            let data = try FileHandle(fileDescriptor: file, closeOnDealloc: false).read(upToCount: 65537) ?? Data()
            let keys = try JSONDecoder().decode(Set<String>.self, from: data)
            guard keys.allSatisfy(TrialExtensionDirectories.safe), SupportFileMap.isValid(Dictionary(uniqueKeysWithValues: keys.map { ($0, Data()) })) else {
                throw Failure.invalid
            }
            return TrialExtensionDirectories.paths(keys)
        }

        static func erase(_ parent: Int32, _ name: String) throws {
            var info = stat()
            if fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
                if errno == ENOENT { return }
                throw Failure.io
            }
            let directory = info.st_mode & S_IFMT == S_IFDIR
            if directory {
                try child(parent, name, create: false)?.clear()
            }
            guard unlinkat(parent, name, directory ? AT_REMOVEDIR : 0) == 0 else { throw Failure.io }
        }

        func clear() throws {
            let scan = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            guard scan >= 0 else { throw Failure.io }
            guard let stream = fdopendir(scan) else { close(scan); throw Failure.io }
            defer { closedir(stream) }
            while true {
                errno = 0
                guard let entry = readdir(stream) else {
                    guard errno == 0 else { throw Failure.io }
                    return
                }
                let count = Int(entry.pointee.d_namlen)
                let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                    String(bytes: $0.prefix(count), encoding: .utf8)
                }
                guard let name else { throw Failure.invalid }
                if name != "." && name != ".." { try Self.erase(fd, name) }
            }
        }
    }
}

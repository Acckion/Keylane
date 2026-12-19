import Darwin
import Foundation

/// Holds a directory descriptor across lookups. Each child must be one component.
final class PrebuiltDirectory {
    private enum Failure: Error { case invalidEntry, limit, io }
    private static let flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
    private let fd: Int32

    init(url: URL) throws {
        guard url.isFileURL, (url.host ?? "").isEmpty,
              let path = url.absoluteURL.path(percentEncoded: true).removingPercentEncoding,
              path.hasPrefix("/"), !path.utf8.contains(0),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
        else { throw Failure.invalidEntry }
        let opened = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_DIRECTORY | O_NOFOLLOW_ANY)
        guard opened >= 0 else { throw Failure.io }
        fd = opened
    }

    private init(ownedFD: Int32) { fd = ownedFD }
    deinit { close(fd) }

    private static func validate(_ name: String) throws {
        guard !name.isEmpty, name != ".", name != "..",
              !name.utf8.contains(0), !name.utf8.contains(47), !name.utf8.contains(92)
        else { throw Failure.invalidEntry }
    }

    func names(limit: Int) throws -> [String] {
        guard limit >= 0 else { throw Failure.limit }
        // A dup shares the enumeration offset with the original descriptor.
        let scan = openat(fd, ".", Self.flags | O_DIRECTORY)
        guard scan >= 0 else { throw Failure.io }
        guard let stream = fdopendir(scan) else {
            close(scan)
            throw Failure.io
        }
        defer { closedir(stream) }
        var result: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw Failure.io }
                return result
            }
            let count = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                String(bytes: $0.prefix(count), encoding: .utf8)
            }
            guard let name else { throw Failure.invalidEntry }
            if name == "." || name == ".." { continue }
            guard result.count < limit else { throw Failure.limit }
            try Self.validate(name)
            result.append(name)
        }
    }

    func directory(_ name: String) throws -> PrebuiltDirectory {
        try Self.validate(name)
        let child = openat(fd, name, Self.flags | O_DIRECTORY)
        guard child >= 0 else { throw Failure.io }
        return PrebuiltDirectory(ownedFD: child)
    }

    private func metadata(_ name: String) throws -> stat {
        try Self.validate(name)
        var info = stat()
        guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw Failure.io }
        guard info.st_mode & S_IFMT == S_IFDIR ||
              (info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1)
        else { throw Failure.invalidEntry }
        return info
    }

    func isDirectory(_ name: String) throws -> Bool {
        try metadata(name).st_mode & S_IFMT == S_IFDIR
    }

    func read(_ name: String, limit: Int) throws -> Data {
        let expected = try metadata(name)
        guard expected.st_mode & S_IFMT == S_IFREG else { throw Failure.invalidEntry }
        guard expected.st_size >= 0, expected.st_size <= limit else { throw Failure.limit }
        let file = openat(fd, name, Self.flags)
        guard file >= 0 else { throw Failure.io }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, info.st_dev == expected.st_dev,
              info.st_ino == expected.st_ino, info.st_size == expected.st_size
        else { throw Failure.invalidEntry }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let remaining = Int(info.st_size) - result.count
            let count = Darwin.read(file, &buffer, min(buffer.count - 1, remaining) + 1)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0, count <= remaining else { throw Failure.io }
            if count == 0 {
                guard remaining == 0, fstat(file, &info) == 0,
                      info.st_nlink == 1, info.st_size == expected.st_size else { throw Failure.io }
                return result
            }
            result.append(contentsOf: buffer.prefix(count))
        }
    }
}

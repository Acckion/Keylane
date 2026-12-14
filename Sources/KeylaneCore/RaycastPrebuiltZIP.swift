#if KEYLANE_LOCAL_STORE_TEST
import Foundation
import zlib

/// Untrusted ZIP32 input. Never restore links, permissions, attributes or executable flags.
package enum RaycastPrebuiltZIP {
    package static func install(_ data: Data, slug: String, into inbox: URL) throws -> RaycastPrebuiltImport.Item {
        try Task.checkCancellation()
        _ = try PrebuiltDirectory(url: inbox)
        guard data.count <= 32 << 20 else { throw ZIPFailure.tooLarge }
        let archive = try DownloadZIP(Data(data))
        let fm = FileManager.default
        let scratch = inbox.appendingPathComponent(".unpack-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }
        let root = try archive.unpack(into: scratch)
        return try RaycastPrebuiltImport.downloaded(PrebuiltDirectory(url: root), slug: slug, into: inbox)
    }
}

private enum ZIPFailure: Error { case invalid, tooLarge }

private struct DownloadZIP {
    private struct Entry {
        let path: String
        let payload: Range<Int>
        let plain: Int
        let method: Int
        let crc: UInt32
    }

    private let data: Data
    private var entries = [Entry]()

    init(_ data: Data) throws {
        self.data = data
        func word(_ offset: Int, _ count: Int = 2) -> Int {
            (0..<count).reduce(0) { $0 | Int(data[offset + $1]) << ($1 * 8) }
        }
        guard data.count >= 22,
              let end = stride(from: data.count - 22, through: max(0, data.count - 65557), by: -1).first(where: {
                  word($0, 4) == 0x06054b50 && $0 + 22 + word($0 + 20) == data.count
              }), word(end + 4, 4) == 0, word(end + 8) == word(end + 10) else { throw ZIPFailure.invalid }
        let count = word(end + 10), central = word(end + 16, 4)
        guard (1...8192).contains(count), central + word(end + 12, 4) == end else { throw ZIPFailure.invalid }
        var cursor = central, total = 0
        var ranges = [Range<Int>]()
        var seen = Set<String>()
        for _ in 0..<count {
            try Task.checkCancellation()
            guard cursor + 46 <= end, word(cursor, 4) == 0x02014b50 else { throw ZIPFailure.invalid }
            let flags = word(cursor + 8), method = word(cursor + 10), crc = word(cursor + 16, 4)
            let size = word(cursor + 20, 4), plain = word(cursor + 24, 4)
            let nameEnd = cursor + 46 + word(cursor + 28)
            let next = nameEnd + word(cursor + 30) + word(cursor + 32)
            let type = word(cursor + 40) & 0xf000
            let local = word(cursor + 42, 4)
            total += plain
            guard total <= 32 << 20, next <= end, word(cursor + 34) == 0,
                  flags & ~0x080e == 0, method == 8 || (method == 0 && size == plain),
                  local + 30 <= central, word(local, 4) == 0x04034b50,
                  word(local + 6) == flags, word(local + 8) == method else { throw ZIPFailure.invalid }
            let raw = data[(cursor + 46)..<nameEnd]
            guard let path = String(data: raw, encoding: .utf8), path.utf8.count <= 1024,
                  !path.utf8.contains(92), !path.utf8.contains(58),
                  path.utf8.filter({ $0 == 47 }).count == path.filter({ $0 == "/" }).count,
                  !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { throw ZIPFailure.invalid }
            let directory = path.hasSuffix("/")
            let key = directory ? String(path.dropLast()) : path
            let parts = key.split(separator: "/", omittingEmptySubsequences: false)
            guard !key.isEmpty, parts.count <= 33, parts.allSatisfy({
                !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255
            }), seen.insert(key.lowercased()).inserted,
                type == 0 || type == (directory ? 0x4000 : 0x8000),
                !directory || plain == 0 else { throw ZIPFailure.invalid }

            let localNameEnd = local + 30 + word(local + 26)
            let payload = localNameEnd + word(local + 28)
            var finish = payload + size
            guard finish <= central, data[(local + 30)..<localNameEnd] == raw else { throw ZIPFailure.invalid }
            var fields = local + 14
            if flags & 8 != 0 {
                guard finish + 12 <= central else { throw ZIPFailure.invalid }
                fields = finish + (word(finish, 4) == 0x08074b50 ? 4 : 0)
                finish = fields + 12
            }
            guard finish <= central, word(fields, 4) == crc, word(fields + 4, 4) == size,
                  word(fields + 8, 4) == plain else { throw ZIPFailure.invalid }
            ranges.append(local..<finish)
            entries.append(Entry(path: path, payload: payload..<(payload + size), plain: plain,
                                 method: method, crc: UInt32(crc)))
            cursor = next
        }
        guard cursor == end else { throw ZIPFailure.invalid }
        ranges.sort { $0.lowerBound < $1.lowerBound }
        for (left, right) in zip(ranges, ranges.dropFirst()) where left.upperBound > right.lowerBound {
            throw ZIPFailure.invalid
        }
    }

    func unpack(into folder: URL) throws -> URL {
        let prefix: String
        if entries.contains(where: { $0.path == "package.json" }) {
            prefix = ""
        } else {
            guard let first = entries.first?.path.split(separator: "/").first else { throw ZIPFailure.invalid }
            prefix = String(first) + "/"
            guard entries.allSatisfy({ $0.path.hasPrefix(prefix) }),
                  entries.contains(where: { $0.path == prefix + "package.json" }) else { throw ZIPFailure.invalid }
        }
        var directories = Set<String>()
        for entry in entries {
            try Task.checkCancellation()
            let body = try decode(entry)
            let path = String(entry.path.dropFirst(prefix.count))
            if path.isEmpty { continue }
            var parent = folder
            for part in path.split(separator: "/").dropLast(path.hasSuffix("/") ? 0 : 1) {
                parent.appendPathComponent(String(part), isDirectory: true)
                if directories.insert(parent.path).inserted {
                    guard directories.count <= 8192 else { throw ZIPFailure.tooLarge }
                    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
                }
            }
            if !path.hasSuffix("/") {
                try body.write(to: folder.appendingPathComponent(path), options: .withoutOverwriting)
            }
        }
        return folder
    }

    private func decode(_ entry: Entry) throws -> Data {
        let input = data.subdata(in: entry.payload)
        let output: Data
        if entry.method == 0 {
            output = input
        } else {
            var stream = z_stream()
            guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                throw ZIPFailure.invalid
            }
            defer { inflateEnd(&stream) }
            output = try input.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> Data in
                stream.next_in = UnsafeMutablePointer(mutating: source.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(source.count)
                var result = Data(count: entry.plain + 1)
                let status = result.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) -> Int32 in
                    stream.next_out = bytes.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(bytes.count)
                    return inflate(&stream, Z_FINISH)
                }
                guard status == Z_STREAM_END, stream.total_in == source.count,
                      stream.total_out == entry.plain else { throw ZIPFailure.invalid }
                result.removeLast()
                return result
            }
        }
        let crc = output.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count)) }
        guard crc == entry.crc else { throw ZIPFailure.invalid }
        return output
    }
}
#endif

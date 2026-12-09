import Darwin
import Foundation
import UniformTypeIdentifiers

/// Keep text selection previews out of Quick Look's TextKit layout cycle.
enum InlineTextPreview {
    static let byteLimit = 64 * 1024

    static func usesSystemPreview(_ url: URL, isDirectory: Bool) -> Bool {
        if isDirectory { return true }
        // Unregistered extensions can still be sniffed as text by Quick Look.
        guard !url.pathExtension.isEmpty, let type = UTType(filenameExtension: url.pathExtension),
              !type.isDynamic else { return false }
        return !type.conforms(to: .text)
    }

    struct Excerpt: Equatable, Sendable {
        let text: String
        let truncated: Bool
    }

    static func read(_ url: URL, cancelled: () -> Bool = { false }) -> Excerpt? {
        guard url.isFileURL, !cancelled() else { return nil }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .volumeIsLocalKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        guard let properties = try? url.resourceValues(forKeys: keys),
              properties.isRegularFile == true, properties.volumeIsLocal == true else { return nil }
        if properties.isUbiquitousItem == true, properties.ubiquitousItemDownloadingStatus != .current,
           properties.ubiquitousItemDownloadingStatus != .downloaded { return nil }

        var entry = stat()
        guard lstat(url.path, &entry) == 0, entry.st_mode & S_IFMT == S_IFREG,
              entry.st_flags & UInt32(SF_DATALESS) == 0, !cancelled() else { return nil }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var opened = stat()
        guard fstat(fd, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG,
              opened.st_dev == entry.st_dev, opened.st_ino == entry.st_ino,
              opened.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }

        var bytes = [UInt8](repeating: 0, count: byteLimit + 1)
        var total = 0
        while total < bytes.count && !cancelled() {
            let offset = total
            let count = bytes.withUnsafeMutableBytes { buffer in
                Darwin.read(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
            }
            if count < 0 { if errno == EINTR { continue }; return nil }
            if count == 0 { break }
            total += count
        }
        guard !cancelled() else { return nil }
        let truncated = total > byteLimit
        let prefix = bytes.prefix(min(total, byteLimit))
        let utf16 = prefix.starts(with: [0xff, 0xfe]) || prefix.starts(with: [0xfe, 0xff])
        let encoding: String.Encoding = utf16 ? .utf16 : .utf8
        // Excerpts can end in the middle of a Unicode scalar.
        for trailing in 0...(truncated ? 3 : 0) where trailing <= prefix.count {
            if let text = String(bytes: prefix.dropLast(trailing), encoding: encoding),
               !text.unicodeScalars.contains(where: { scalar in
                   scalar.value < 0x20 && ![0x09, 0x0a, 0x0d].contains(scalar.value)
               }) {
                return Excerpt(text: text, truncated: truncated)
            }
        }
        return nil
    }
}

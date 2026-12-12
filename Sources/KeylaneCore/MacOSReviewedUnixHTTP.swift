import Darwin
import Foundation

/// Grants one filesystem socket, never a TCP destination or redirect.
struct MacOSReviewedUnixHTTP: Sendable {
    private let approvedPath: String
    private let device: dev_t
    private let inode: ino_t
    private let authorized: @Sendable () -> Bool
    private static let limit = MacOSReviewedHTTP.bodyLimit

    private static func socket(_ path: String) -> stat? {
        var info = stat()
        guard path.hasPrefix("/"), path.utf8.count < 104,
              path.utf8.allSatisfy({ $0 >= 32 && $0 != 127 }),
              path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK else { return nil }
        // Never give a shared writable directory control of the pathname curl opens.
        let file = URL(fileURLWithPath: path)
        let parent = file.deletingLastPathComponent()
        var directory = stat()
        // Foundation can shorten /private/tmp to /tmp. Compare the actual filesystem path.
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        guard String(cString: resolved).utf8.elementsEqual(path.utf8),
              stat(parent.path, &directory) == 0, directory.st_uid == geteuid(),
              directory.st_mode & 0o022 == 0, info.st_uid == geteuid() else { return nil }
        return info
    }

    init?(approvedPath: String, authorized: @escaping @Sendable () -> Bool) {
        guard let info = Self.socket(approvedPath) else { return nil }
        self.approvedPath = approvedPath
        device = info.st_dev
        inode = info.st_ino
        self.authorized = authorized
    }

    var allowed: Bool {
        guard authorized(), let info = Self.socket(approvedPath) else { return false }
        return info.st_dev == device && info.st_ino == inode
    }

    private func check() throws {
        try Task.checkCancellation()
        guard allowed else { throw URLError(.noPermissionsToReadFile) }
    }

    private static func validURL(_ url: String) -> Bool {
        guard url.utf8.count <= 8192, url.hasPrefix("http://"),
              url.utf8.allSatisfy({ (33...126).contains($0) && $0 != 92 && $0 != 35 }),
              !url.lowercased().contains("%0d"), !url.lowercased().contains("%0a"),
              let slash = url.dropFirst(7).firstIndex(of: "/"),
              let components = URLComponents(string: url), components.host == "localhost"
        else { return false }
        let authority = url.dropFirst(7)[..<slash]
        if authority == "localhost" { return true }
        guard authority.hasPrefix("localhost:"),
              let port = UInt16(authority.dropFirst(10)), port > 0 else { return false }
        return authority == "localhost:\(port)"
    }

    private static let blocked: Set<String> = [
        "host", "content-length", "connection", "keep-alive", "transfer-encoding",
        "te", "trailer", "upgrade", "expect", "authorization", "www-authenticate",
        "cookie", "cookie2", "set-cookie", "set-cookie2", "authentication-info"
    ]

    private static func headerAllowed(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix("proxy-") && !blocked.contains(name)
            && name.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }

    func perform(path: String, url: String, method: String, headers: [String: String], body: Data)
        async throws -> (status: Int, headers: [String: String], body: Data) {
        try check()
        guard path.utf8.elementsEqual(approvedPath.utf8), Self.validURL(url),
              ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE"].contains(method),
              body.count <= MacOSReviewedHTTP.requestBodyLimit, body.isEmpty || !["GET", "HEAD"].contains(method),
              headers.count <= MacOSReviewedHTTP.requestHeaderLimit else { throw URLError(.badURL) }

        var args = ["--disable", "--noproxy", "*", "--unix-socket", approvedPath,
                    "--proto", "=http", "--globoff", "--silent", "--max-time", "10",
                    "--max-filesize", String(Self.limit), "--request", method,
                    "--write-out", "%{response_code}\n%{header_json}", "--url", url]
        var names = Set<String>()
        var remaining = MacOSReviewedHTTP.headerLimit
        for (key, value) in headers {
            remaining -= key.utf8.count + value.utf8.count
            guard remaining >= 0, key.utf8.allSatisfy({ $0 < 128 }),
                  Self.headerAllowed(key.lowercased()), names.insert(key.lowercased()).inserted,
                  value.utf8.allSatisfy({ (32...126).contains($0) })
            else { throw URLError(.badURL) }
            args += ["--header", value.isEmpty ? "\(key);" : "\(key): \(value)"]
        }

        let files = FileManager.default
        let scratch = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: scratch, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: scratch) }
        let output = scratch.appendingPathComponent("response")
        if method == "HEAD" { args += ["--head", "--output", "/dev/null"] }
        else { args += ["--output", output.path] }
        if !body.isEmpty {
            let input = scratch.appendingPathComponent("request")
            try body.write(to: input)
            args += ["--data-binary", "@" + input.path]
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.environment = [:]
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        let fd = pipe.fileHandleForReading.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw URLError(.cannotOpenFile) }
        try check()
        try process.run()
        defer {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        var metadata = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            try check()
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count == 0 { break }
            if count < 0 {
                guard errno == EAGAIN || errno == EINTR else { throw URLError(.badServerResponse) }
                try await Task.sleep(for: .milliseconds(10))
                continue
            }
            guard metadata.count + count <= MacOSReviewedHTTP.headerLimit else { throw URLError(.dataLengthExceedsMaximum) }
            metadata.append(contentsOf: buffer.prefix(count))
        }
        process.waitUntilExit()
        try check()
        guard process.terminationStatus == 0, metadata.count > 4, metadata[3] == 10,
              let status = Int(String(decoding: metadata.prefix(3), as: UTF8.self)),
              (200...599).contains(status) else { throw URLError(.badServerResponse) }
        let raw = try JSONDecoder().decode([String: [String]].self, from: metadata.dropFirst(4))
        var result = [String: String]()
        for (key, values) in raw where Self.headerAllowed(key.lowercased()) {
            let value = values.joined(separator: ", ")
            guard !value.utf8.contains(where: { $0 == 0 || $0 == 10 || $0 == 13 })
            else { throw URLError(.badServerResponse) }
            result[key.lowercased()] = value
        }
        let data = method == "HEAD" ? Data() : try Data(contentsOf: output)
        guard data.count <= Self.limit else { throw URLError(.dataLengthExceedsMaximum) }
        try check()
        return (status, result, data)
    }
}

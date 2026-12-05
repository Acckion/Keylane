import Foundation

/// Metadata only: never opens file contents or initiates cloud downloads.
public struct IncomingFile: Identifiable, Equatable, Sendable {
    public let url: URL
    public let modified: Date
    public let size: Int64
    public let directory: Bool
    public var id: String { url.standardizedFileURL.path }
    public init(url: URL, modified: Date, size: Int64, directory: Bool = false) {
        self.url = url; self.modified = modified; self.size = size; self.directory = directory
    }
}

public enum IncomingFiles {
    public static func isCompleteName(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return !name.hasPrefix(".") && !["crdownload", "download", "part", "partial", "tmp", "temp", "filepart"].contains(url.pathExtension.lowercased())
    }
    /// One folder level, so browsing Downloads never walks the whole disk.
    public static func scan(_ folder: URL) throws -> [IncomingFile] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey,
            .contentModificationDateKey, .fileSizeKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
        var files: [IncomingFile] = []
        for url in urls {
            if Task.isCancelled { throw CancellationError() }
            guard isCompleteName(url), let values = try? url.resourceValues(forKeys: keys), values.isSymbolicLink != true,
                  values.isRegularFile == true || values.isDirectory == true else { continue }
            if values.isUbiquitousItem == true && values.ubiquitousItemDownloadingStatus != .current && values.ubiquitousItemDownloadingStatus != .downloaded { continue }
            files.append(.init(url: url, modified: values.contentModificationDate ?? .distantPast,
                               size: Int64(values.fileSize ?? 0), directory: values.isDirectory == true))
        }
        return files.sorted { $0.modified == $1.modified ? $0.id < $1.id : $0.modified > $1.modified }
    }
}

/// Seed existing files without emitting them; emit each newly observed path once after it settles.
/// This is a filesystem heuristic, not a browser download-completion API.
public struct IncomingFileTracker {
    private var known: Set<String>?
    private var pending: [String: (file: IncomingFile, since: Date, order: Int)] = [:]
    public init() {}
    public var isSeeded: Bool { known != nil }
    public var needsRescan: Bool { !pending.isEmpty }
    public var pendingFiles: [IncomingFile] {
        pending.values.sorted { $0.order < $1.order }.map(\.file)
    }
    public mutating func reset() { known = nil; pending = [:] }
    public mutating func update(_ files: [IncomingFile], now: Date = Date(), settle: TimeInterval = 2) -> [IncomingFile] {
        update(files, now: now, settleFor: { _ in settle })
    }

    public func nextRescanDelay(now: Date = Date(), settleFor: (IncomingFile) -> TimeInterval) -> TimeInterval? {
        pending.values.map { entry in
            let stableSince = max(entry.since, entry.file.modified)
            return max(0, settleFor(entry.file) - now.timeIntervalSince(stableSince))
        }.min()
    }

    public mutating func update(_ files: [IncomingFile], now: Date = Date(),
                                settleFor: (IncomingFile) -> TimeInterval) -> [IncomingFile] {
        let paths = Set(files.map(\.id))
        guard let old = known else { known = paths; return [] }
        known = old.intersection(paths)
        return advance(files.filter { !old.contains($0.id) }, now: now, settleFor: settleFor)
    }

    /// Visibility changes are catalog maintenance, not newly captured files.
    public mutating func establishHistoricalPaths(_ paths: Set<String>) {
        known?.formUnion(paths)
        for path in paths { pending.removeValue(forKey: path) }
    }

    public mutating func dismissPending(where contains: (String) -> Bool) {
        pending = pending.filter { !contains($0.key) }
    }

    /// Apply a bounded path update without replacing the rest of the directory baseline.
    public mutating func observeChanges(_ files: [IncomingFile], paths: Set<String>, now: Date = Date(),
                                        settleFor: (IncomingFile) -> TimeInterval) -> [IncomingFile] {
        guard let old = known else { return [] }
        let present = Set(files.map(\.id))
        let absent = paths.subtracting(present)
        known?.subtract(absent)
        for path in absent { pending.removeValue(forKey: path) }
        let changed = files.filter { paths.contains($0.id) && !old.contains($0.id) }
        // Include the other outstanding candidates so their timers/baseline are intact.
        let rest = pendingFiles.filter { !paths.contains($0.id) }
        return advance(rest + changed, now: now, settleFor: settleFor, eligibleToEmit: present)
    }

    /// Recheck only the outstanding candidates. A missing candidate disappears without
    /// discarding the baseline of already seen files that are not part of this probe.
    public mutating func recheckPending(_ files: [IncomingFile], now: Date = Date(),
                                      settleFor: (IncomingFile) -> TimeInterval) -> [IncomingFile] {
        advance(files.filter { pending[$0.id] != nil }, now: now, settleFor: settleFor)
    }

    private mutating func advance(_ files: [IncomingFile], now: Date,
                                  settleFor: (IncomingFile) -> TimeInterval,
                                  eligibleToEmit: Set<String>? = nil) -> [IncomingFile] {
        let candidates = files.filter { IncomingFiles.isCompleteName($0.url) }
        let paths = Set(candidates.map(\.id))
        pending = pending.filter { paths.contains($0.key) }
        var ready: [IncomingFile] = []
        for (order, file) in candidates.enumerated() {
            if let previous = pending[file.id], previous.file == file {
                if (eligibleToEmit?.contains(file.id) ?? true),
                   now.timeIntervalSince(max(previous.since, file.modified)) >= settleFor(file) {
                    ready.append(file); pending.removeValue(forKey: file.id)
                } else {
                    pending[file.id]?.order = order
                }
            } else { pending[file.id] = (file, now, order) }
        }
        known?.formUnion(ready.map(\.id))
        return ready
    }
}

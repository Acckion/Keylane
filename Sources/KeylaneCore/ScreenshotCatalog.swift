import CoreServices
import Foundation
import UniformTypeIdentifiers

public struct ScreenshotMedia: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable { case image, movie }
    public let url: URL
    public let catalogPath: String
    public let date: Date
    public let modified: Date
    public let size: Int
    public let kind: Kind
    public let needsCloudAccess: Bool
    public let isCloudManaged: Bool
    public struct Identity: Codable, Hashable, Sendable {
        fileprivate let volume: Data
        fileprivate let file: Data

        public func matches(_ values: URLResourceValues) -> Bool {
            volume == values.volumeIdentifier as? Data && file == values.fileResourceIdentifier as? Data
        }
    }

    public internal(set) var identity: Identity? = nil
    init(url: URL, date: Date, modified: Date, size: Int, kind: Kind, needsCloudAccess: Bool,
         identity: Identity? = nil, catalogPath: String? = nil, isCloudManaged: Bool = false) {
        self.url = url
        self.catalogPath = catalogPath ?? url.standardizedFileURL.path
        self.date = date
        self.modified = modified
        self.size = size
        self.kind = kind
        self.needsCloudAccess = needsCloudAccess
        self.isCloudManaged = isCloudManaged || needsCloudAccess
        self.identity = identity
    }

    public var id: String { url.path }
    public var name: String { url.lastPathComponent }

    public func precedes(_ other: Self) -> Bool {
        date == other.date ? id < other.id : date > other.date
    }
}

public struct ScreenshotScan: Sendable {
    public let items: [ScreenshotMedia]
    public let inaccessibleFolders: Int
    public let hiddenDirectories: Set<String>
    public let visitedDirectories: Set<String>
}

public enum ScreenshotCatalog {
    private static let mediaKeys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isHiddenKey, .creationDateKey,
        .contentModificationDateKey, .fileSizeKey, .fileAllocatedSizeKey, .isUbiquitousItemKey,
        .ubiquitousItemDownloadingStatusKey, .fileResourceIdentifierKey, .volumeIdentifierKey]

    public struct PathChanges: Sendable {
        public let items: [ScreenshotMedia]
        public let incoming: [IncomingFile]
        public let visibility: [DirectoryVisibility]
    }

    public struct DirectoryVisibility: Sendable {
        public let path: String
        /// No snapshot when the directory became hidden.
        public let revealed: ScreenshotScan?
    }

    public static func scan(folders: [URL], includeAllMedia: Bool) -> ScreenshotScan {
        let keys = mediaKeys
        let manager = FileManager.default
        var items: [ScreenshotMedia] = []
        var seen: Set<String> = []
        var unreadable: Set<String> = []
        var hiddenDirectories: Set<String> = []
        var visitedDirectories: Set<String> = []
        for folder in folders {
            guard !Task.isCancelled else { break }
            let access = folder.startAccessingSecurityScopedResource()
            defer { if access { folder.stopAccessingSecurityScopedResource() } }
            guard let children = manager.enumerator(at: folder, includingPropertiesForKeys: Array(keys),
                options: [.skipsPackageDescendants], errorHandler: { url, _ in
                    unreadable.insert(url.path)
                    return true
                }) else { unreadable.insert(folder.path); continue }
            for case let url as URL in children {
                guard !Task.isCancelled else { break }
                if url.lastPathComponent.hasPrefix(".") { children.skipDescendants(); continue }
                guard let values = try? url.resourceValues(forKeys: keys) else { continue }
                if values.isDirectory == true, values.isSymbolicLink != true {
                    let path = url.standardizedFileURL.path
                    visitedDirectories.insert(path)
                    if values.isHidden == true {
                        hiddenDirectories.insert(path)
                        children.skipDescendants()
                    }
                }
                if values.isHidden == true { continue }
                guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                guard let kind = mediaKind(url) else { continue }
                let catalogPath = url.standardizedFileURL.path
                guard seen.insert(catalogPath).inserted else { continue }
                if !includeAllMedia && !isSystemCapture(url) { continue }
                items.append(makeMedia(url, catalogPath: catalogPath, kind: kind, values: values))
            }
        }
        return ScreenshotScan(items: items.sorted(by: { $0.precedes($1) }), inaccessibleFolders: unreadable.count,
                              hiddenDirectories: hiddenDirectories, visitedDirectories: visitedDirectories)
    }

    private static func makeMedia(_ url: URL, catalogPath: String, kind: ScreenshotMedia.Kind, values: URLResourceValues) -> ScreenshotMedia {
        let modified = values.contentModificationDate ?? .distantPast
        let identity: ScreenshotMedia.Identity?
        if let volume = values.volumeIdentifier as? Data, let file = values.fileResourceIdentifier as? Data {
            identity = .init(volume: volume, file: file)
        } else { identity = nil }
        // Provider metadata can disappear while a file is being materialized.
        let cloudManaged = values.isUbiquitousItem == true || values.ubiquitousItemDownloadingStatus != nil
            || catalogPath.contains("/Library/Mobile Documents/") || catalogPath.contains("/Library/CloudStorage/")
        return .init(url: url, date: values.creationDate ?? modified, modified: modified,
                     size: values.fileSize ?? 0, kind: kind, needsCloudAccess: needsCloudAccess(url, values: values),
                     identity: identity, catalogPath: catalogPath, isCloudManaged: cloudManaged)
    }

    /// Metadata-only admission on a bounded set of changed paths. It never enumerates
    /// siblings or follows a nested symlink to another location.
    public static func probeChanges(paths: [String], in folders: [URL], includeAllMedia: Bool,
                                    directories: Set<String> = [], previouslyHidden: Set<String> = []) throws -> PathChanges {
        let access = folders.filter { $0.startAccessingSecurityScopedResource() }
        defer { access.forEach { $0.stopAccessingSecurityScopedResource() } }
        let roots = folders.map { folder in
            let logical = folder.standardizedFileURL.path
            let physical = folder.resolvingSymlinksInPath().path
            return (logical == "/" ? "/" : logical + "/", physical == "/" ? "/" : physical + "/")
        }
        func authorizedBelowRoot(_ url: URL) -> Bool {
            let path = url.path
            // Explicitly selected roots already define their own visibility policy.
            guard !folders.contains(where: { $0.standardizedFileURL.path == path }),
                  let root = roots.filter({ path.hasPrefix($0.0) }).max(by: { $0.0.count < $1.0.count }) else { return false }
            let relative = path.dropFirst(root.0.count)
            let components = relative.split(separator: "/")
            guard !components.isEmpty, !components.contains(where: { $0.hasPrefix(".") }),
                  url.resolvingSymlinksInPath().path == root.1 + relative else { return false }
            var parent = URL(fileURLWithPath: root.0, isDirectory: true)
            for part in components.dropLast() {
                parent.appendPathComponent(String(part), isDirectory: true)
                guard let values = try? parent.resourceValues(forKeys: [.isPackageKey, .isSymbolicLinkKey, .isHiddenKey]),
                      values.isPackage != true, values.isSymbolicLink != true, values.isHidden != true else { return false }
            }
            return true
        }

        var incoming: [IncomingFile] = []
        let items: [ScreenshotMedia] = try paths.compactMap { candidate in
            try Task.checkCancellation()
            // Reconstruct the URL rather than reusing resource values cached by a scan.
            let url = URL(fileURLWithPath: candidate).standardizedFileURL
            guard authorizedBelowRoot(url) else { return nil }
            let values: URLResourceValues
            do { values = try url.resourceValues(forKeys: mediaKeys) }
            catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                return nil
            }
            guard values.isRegularFile == true, values.isSymbolicLink != true, values.isHidden != true,
                  let kind = mediaKind(url) else { return nil }
            let systemCapture = isSystemCapture(url)
            guard includeAllMedia || systemCapture else { return nil }
            let item = makeMedia(url, catalogPath: url.path, kind: kind, values: values)
            if systemCapture, !item.needsCloudAccess, IncomingFiles.isCompleteName(url) {
                incoming.append(.init(url: url, modified: item.modified, size: Int64(item.size)))
            }
            return item
        }
        let visibility: [DirectoryVisibility] = try directories.sorted().compactMap { path in
            try Task.checkCancellation()
            let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            guard authorizedBelowRoot(url),
                  let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isHiddenKey, .isPackageKey, .isSymbolicLinkKey]),
                  values.isDirectory == true, values.isPackage != true, values.isSymbolicLink != true,
                  let hidden = values.isHidden, hidden != previouslyHidden.contains(url.path) else { return nil }
            // FSEvents uses the same flags for an ordinary directory mtime update.
            // Only a visibility transition may remove or reconcile this subtree.
            return .init(path: url.path, revealed: hidden ? nil : scan(folders: [url], includeAllMedia: includeAllMedia))
        }
        return .init(items: items, incoming: incoming, visibility: visibility)
    }

    public static func probeIncoming(paths: [String], in folders: [URL]) throws -> [IncomingFile] {
        try probeChanges(paths: paths, in: folders, includeAllMedia: false).incoming
    }

    /// Fresh metadata for already pending captures, without re-enumerating their library.
    public static func recheckIncoming(_ candidates: [IncomingFile], in folders: [URL]) throws -> [IncomingFile] {
        try probeIncoming(paths: candidates.map(\.id), in: folders)
    }

    public static func needsCloudAccess(_ url: URL, values: URLResourceValues) -> Bool {
        (values.isUbiquitousItem == true && values.ubiquitousItemDownloadingStatus != .current
         && values.ubiquitousItemDownloadingStatus != .downloaded)
            || (url.path.contains("/Library/CloudStorage/") && (values.fileAllocatedSize ?? 0) == 0)
    }

    private static func mediaKind(_ url: URL) -> ScreenshotMedia.Kind? {
        switch url.pathExtension.lowercased() {
        case "png", "jpeg", "jpg", "heif", "heic", "gif", "tiff", "tif", "webp", "bmp", "avif":
            return .image
        case "mov", "mp4", "m4v", "avi", "webm":
            return .movie
        default:
            let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)
                ?? UTType(filenameExtension: url.pathExtension)
            if type?.conforms(to: .image) == true { return .image }
            if type?.conforms(to: .movie) == true { return .movie }
            return nil
        }
    }

    public static func isSystemCapture(_ url: URL) -> Bool {
        let filename = url.lastPathComponent.lowercased()
        if ["screenshot", "screen shot", "screen recording", "截屏", "截图", "录屏", "螢幕快照", "螢幕錄製",
            "bildschirmfoto", "bildschirmaufnahme", "capture d’écran", "capture d'écran",
            "enregistrement de l’écran", "enregistrement de l'écran"]
            .contains(where: { filename.hasPrefix($0) }) { return true }
        guard let metadata = MDItemCreateWithURL(nil, url as CFURL) else { return false }
        return (MDItemCopyAttribute(metadata, "kMDItemIsScreenCapture" as CFString) as? Bool) == true
    }
}

public struct ScreenshotQuery: Sendable {
    public let name: String
    public let text: String
    public let date: String
    private let calendar: Calendar
    private let dateRange: DateInterval?
    private let nameDateRange: DateInterval?
    private let dateComponents: [Int]
    private let nameDateComponents: [Int]

    public init(_ query: String, calendar: Calendar = .current, now: Date = Date()) {
        self.calendar = calendar
        let expression = try! NSRegularExpression(pattern: #"(?i)(?:^|\s)(name|text|date|名称|文字|日期)[:：]\s*"#)
        let input = query as NSString
        let fields = expression.matches(in: query, range: NSRange(location: 0, length: input.length))
        var names = [input.substring(to: fields.first?.range.location ?? input.length)]
        var text = ""
        var date = ""
        for (index, field) in fields.enumerated() {
            let start = NSMaxRange(field.range)
            let end = index + 1 < fields.count ? fields[index + 1].range.location : input.length
            let value = input.substring(with: NSRange(location: start, length: end - start))
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"“”"))
            switch input.substring(with: field.range(at: 1)).lowercased() {
            case "text", "文字": text = value
            case "date", "日期": date = value
            default: names.append(value)
            }
        }
        self.name = names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
        self.text = text
        self.date = date.lowercased()
        dateRange = Self.relativeRange(self.date, calendar: calendar, now: now)
        nameDateRange = Self.relativeRange(self.name.lowercased(), calendar: calendar, now: now)
        dateComponents = Self.parseAbsoluteDate(self.date)
        nameDateComponents = Self.parseAbsoluteDate(self.name)
    }

    public func matchesMetadata(_ item: ScreenshotMedia) -> Bool {
        guard date.isEmpty || matches(dateComponents, range: dateRange, captureDate: item.date) else { return false }
        return name.isEmpty || item.name.localizedStandardContains(name)
            || matches(nameDateComponents, range: nameDateRange, captureDate: item.date)
    }

    private static func relativeRange(_ input: String, calendar: Calendar, now: Date) -> DateInterval? {
        let component: Calendar.Component
        let offset: Int
        switch input.split(whereSeparator: \.isWhitespace).joined(separator: " ") {
        case "today", "今天", "今日": (component, offset) = (.day, 0)
        case "yesterday", "昨天", "昨日": (component, offset) = (.day, -1)
        case "this week", "本周", "这周", "本週", "這週": (component, offset) = (.weekOfYear, 0)
        case "last week", "上周", "上週": (component, offset) = (.weekOfYear, -1)
        case "this month", "本月", "这个月", "這個月": (component, offset) = (.month, 0)
        case "last month", "上月", "上个月", "上個月": (component, offset) = (.month, -1)
        case "this year", "今年", "本年": (component, offset) = (.year, 0)
        case "last year", "去年", "上年": (component, offset) = (.year, -1)
        default: return nil
        }
        guard let date = calendar.date(byAdding: component, value: offset, to: now) else { return nil }
        return calendar.dateInterval(of: component, for: date)
    }

    private static func parseAbsoluteDate(_ input: String) -> [Int] {
        let pieces = input.replacingOccurrences(of: "/", with: "-").split(separator: "-", omittingEmptySubsequences: false)
        guard (1...3).contains(pieces.count), pieces.first?.count == 4 else { return [] }
        let numbers = pieces.compactMap { Int($0) }
        return numbers.count == pieces.count ? numbers : []
    }

    private func matches(_ numbers: [Int], range: DateInterval?, captureDate: Date) -> Bool {
        if let range { return captureDate >= range.start && captureDate < range.end }
        guard !numbers.isEmpty else { return false }
        let components = calendar.dateComponents([.year, .month, .day], from: captureDate)
        return components.year == numbers[0]
            && (numbers.count < 2 || components.month == numbers[1])
            && (numbers.count < 3 || components.day == numbers[2])
    }
}

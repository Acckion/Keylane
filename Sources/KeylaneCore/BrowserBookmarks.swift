import Foundation

package enum BookmarkBrowser: String, CaseIterable, Sendable {
    case safari = "Safari"
    case chrome = "Chrome"
    case edge = "Edge"

    package var bundleIdentifier: String {
        switch self {
        case .safari: "com.apple.Safari"
        case .chrome: "com.google.Chrome"
        case .edge: "com.microsoft.edgemac"
        }
    }

    fileprivate var dataDirectory: String {
        switch self {
        case .safari: "Safari"
        case .chrome: "Application Support/Google/Chrome"
        case .edge: "Application Support/Microsoft Edge"
        }
    }
}

package struct BrowserBookmark: Identifiable, Equatable, Sendable {
    // Store-qualified IDs are retained as aliases when the same link is in two stores.
    fileprivate var persistentIDs: Set<String>
    fileprivate let snapshotID = UUID()
    package var id: String { persistentIDs.min() ?? "snapshot/\(snapshotID)" }
    package let browser: BookmarkBrowser
    package let profile: String?
    package let title: String
    package let url: URL
    package let folder: String
}

/// One snapshot owns both the displayed rows and the target of Open and Copy.
package struct BrowserBookmarkSelection: Equatable {
    package private(set) var results: [BrowserBookmark] = []
    package private(set) var selectedID: String?

    package init() {}

    package func target(expectedID: String? = nil) -> BrowserBookmark? {
        guard let selectedID, expectedID == nil || expectedID == selectedID else { return nil }
        return results.first { $0.id == selectedID }
    }

    package mutating func select(_ id: String) {
        selectedID = results.first { $0.id == id }?.id
    }

    package mutating func replace(with matches: [BrowserBookmark], reset: Bool) {
        let previous = target()
        results = matches
        if reset {
            selectedID = matches.first?.id
        } else if let previous, !previous.persistentIDs.isEmpty {
            let candidates = matches.filter {
                !$0.persistentIDs.isDisjoint(with: previous.persistentIDs)
            }
            // An edited destination or a split deduplication group needs an explicit selection.
            selectedID = candidates.count == 1 && candidates[0].url == previous.url ? candidates[0].id : nil
        } else {
            selectedID = nil
        }
    }

    package mutating func move(_ delta: Int) {
        guard !results.isEmpty, delta != 0 else { return }
        guard let selectedID, let index = results.firstIndex(where: { $0.id == selectedID }) else {
            self.selectedID = (delta > 0 ? results.first : results.last)?.id
            return
        }
        self.selectedID = results[(index + delta % results.count + results.count) % results.count].id
    }
}

package struct BrowserBookmarkCatalog: Sendable {
    package enum Issue: Equatable, Sendable { case permission, unreadable, encrypted }
    package private(set) var issues: [BookmarkBrowser: Issue] = [:]
    private var entries: [SearchEntry] = []

    private struct SearchEntry: Sendable {
        let bookmark: BrowserBookmark
        let title: String
        let searchable: String
        init(_ bookmark: BrowserBookmark) {
            self.bookmark = bookmark
            title = BrowserBookmarkCatalog.fold(bookmark.title)
            searchable = BrowserBookmarkCatalog.fold([
                bookmark.title, bookmark.url.absoluteString, bookmark.folder,
                bookmark.browser.rawValue, bookmark.profile ?? ""
            ].joined(separator: " "))
        }
    }

    package init() {}

    package static func load(library: URL) -> Self {
        var result = Self()
        var bookmarks: [BrowserBookmark] = []
        var positions: [String: Int] = [:]
        for browser in BookmarkBrowser.allCases where !Task.isCancelled {
            let root = library.appendingPathComponent(browser.dataDirectory, isDirectory: true)
            do {
                let files: [(URL, String?)]
                if browser == .safari {
                    files = [(root.appendingPathComponent("Bookmarks.plist"), nil)]
                } else {
                    let profiles = try FileManager.default.contentsOfDirectory(at: root,
                        includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: .skipsHiddenFiles)
                        .filter { url in
                            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                            return values?.isDirectory == true && values?.isSymbolicLink != true
                                && !["Guest Profile", "System Profile"].contains(url.lastPathComponent)
                        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
                    files = profiles.flatMap { profile in
                        ["Bookmarks", "AccountBookmarks"].map {
                            (profile.appendingPathComponent($0), Optional(profile.lastPathComponent))
                        }
                    }
                }
                for (file, profile) in files where !Task.isCancelled {
                    do {
                        let data = try read(file)
                        let rows = try parse(data, browser: browser, profile: profile, store: file.lastPathComponent)
                        for row in rows {
                            // A local and an account store can contain the same bookmark.
                            let key = [browser.rawValue, profile ?? "", row.title, row.folder, row.url.absoluteString]
                                .map { "\($0.utf8.count):\($0)" }.joined()
                            if let index = positions[key] {
                                bookmarks[index].persistentIDs.formUnion(row.persistentIDs)
                            } else {
                                positions[key] = bookmarks.count
                                bookmarks.append(row)
                            }
                        }
                    } catch {
                        if browser != .safari, Self.isMissing(error), Self.hasEncryptedStore(for: file) {
                            if result.issues[browser] == nil { result.issues[browser] = .encrypted }
                        } else {
                            result.record(error, browser: browser)
                        }
                    }
                }
            } catch { result.record(error, browser: browser) }
        }
        result.entries = bookmarks.map(SearchEntry.init)
        return result
    }

    package func search(_ query: String, browser: BookmarkBrowser? = nil, limit: Int = 200) -> [BrowserBookmark] {
        guard limit > 0 else { return [] }
        let normalized = Self.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        let tokens = normalized.split(whereSeparator: \.isWhitespace)
        var exact: [BrowserBookmark] = [], prefix: [BrowserBookmark] = [], other: [BrowserBookmark] = []
        for entry in entries where browser == nil || entry.bookmark.browser == browser {
            if tokens.isEmpty {
                other.append(entry.bookmark)
                if other.count == limit { break }
            } else if tokens.allSatisfy({ entry.searchable.contains($0) }) {
                if entry.title == normalized {
                    if exact.count < limit { exact.append(entry.bookmark) }
                } else if entry.title.hasPrefix(normalized) {
                    if prefix.count < limit { prefix.append(entry.bookmark) }
                } else if other.count < limit { other.append(entry.bookmark) }
            }
        }
        return Array((exact + prefix + other).prefix(limit))
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    private static func isMissing(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code)
    }

    private static func hasEncryptedStore(for file: URL) -> Bool {
        let prefix = "Encrypted" + file.lastPathComponent
        return [prefix + "2", prefix].contains { name in
            let url = file.deletingLastPathComponent().appendingPathComponent(name)
            return (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }

    private mutating func record(_ error: Error, browser: BookmarkBrowser) {
        if Self.isMissing(error) { return }
        // FileHandle can wrap a read denial in a Foundation error (including
        // fileWriteNoPermission). Use its underlying POSIX cause when present.
        func isDenied(_ error: NSError) -> Bool {
            (error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoPermissionError)
                || (error.domain == NSPOSIXErrorDomain && [Int(EACCES), Int(EPERM)].contains(error.code))
        }
        let error = error as NSError
        let denied = isDenied(error) || (error.userInfo[NSUnderlyingErrorKey] as? NSError).map(isDenied) == true
        if issues[browser] != .permission { issues[browser] = denied ? .permission : .unreadable }
    }

    private static func read(_ file: URL) throws -> Data {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw CocoaError(.fileReadCorruptFile) }
        let limit = 32 * 1024 * 1024
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw CocoaError(.fileReadTooLarge) }
        return data
    }

    private static func parse(_ data: Data, browser: BookmarkBrowser, profile: String?, store: String) throws -> [BrowserBookmark] {
        typealias Node = [String: Any]
        let roots: [Node]
        if browser == .safari {
            guard let root = try PropertyListSerialization.propertyList(from: data, format: nil) as? Node,
                  let children = root["Children"] as? [Node] else { throw CocoaError(.fileReadCorruptFile) }
            roots = children
        } else {
            guard let document = try JSONSerialization.jsonObject(with: data) as? Node,
                  let folders = document["roots"] as? [String: Node] else { throw CocoaError(.fileReadCorruptFile) }
            roots = folders.keys.sorted().compactMap { folders[$0] }
        }
        var bookmarks: [BrowserBookmark] = []
        func visit(_ node: Node, folder: [String], depth: Int) {
            guard depth <= 64, !Task.isCancelled else { return }
            let safari = browser == .safari
            let isFolder = safari ? node["WebBookmarkType"] as? String == "WebBookmarkTypeList" : node["type"] as? String == "folder"
            let isLink = safari ? node["WebBookmarkType"] as? String == "WebBookmarkTypeLeaf" : node["type"] as? String == "url"
            if isFolder, let children = node[safari ? "Children" : "children"] as? [Node] {
                let name = node[safari ? "Title" : "name"] as? String ?? ""
                let next = name.isEmpty ? folder : folder + [name]
                for child in children {
                    visit(child, folder: next, depth: depth + 1)
                }
            } else if isLink, let value = node[safari ? "URLString" : "url"] as? String,
                      let url = URL(string: value), let host = url.host, !host.isEmpty,
                      ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.user == nil, url.password == nil {
                let name = (safari ? (node["URIDictionary"] as? Node)?["title"] as? String : node["name"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                // Old Chromium numeric IDs may be reassigned. Only durable UUIDs
                // are eligible for restoring a selection across reads.
                let uuid = (node[safari ? "WebBookmarkUUID" : "guid"] as? String).flatMap(UUID.init(uuidString:))
                let identity = uuid.map { [browser.rawValue, profile ?? "", store, $0.uuidString].joined(separator: "/") }
                bookmarks.append(.init(persistentIDs: Set(identity.map { [$0] } ?? []),
                                       browser: browser, profile: profile, title: name.isEmpty ? host : name,
                                       url: url, folder: folder.joined(separator: " › ")))
            }
        }
        for node in roots { visit(node, folder: [], depth: 0) }
        let identities = bookmarks.flatMap(\.persistentIDs)
        let counts = identities.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        for index in bookmarks.indices {
            bookmarks[index].persistentIDs = bookmarks[index].persistentIDs.filter { counts[$0] == 1 }
        }
        return bookmarks
    }
}

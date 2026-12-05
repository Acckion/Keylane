import XCTest
@testable import KeylaneCore

final class ScreenshotCatalogTests: XCTestCase {
    func testScopeOnlyIncludesMediaAndAvoidsSymlinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let sub = root.appendingPathComponent("Nested", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["截屏 2026-11-11.png", "Screen Recording.mov", "ordinary.jpeg", "notes.txt", ".hidden.png",
                     "Bildschirmfoto 2026-11-11.png", "Capture d’écran 2026-11-11.png"] {
            try Data([1]).write(to: sub.appendingPathComponent(name))
        }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Screenshot Linked.png"),
                                                  withDestinationURL: sub.appendingPathComponent("ordinary.jpeg"))
        let captures = ScreenshotCatalog.scan(folders: [root, sub], includeAllMedia: false)
        XCTAssertEqual(Set(captures.items.map(\.name)),
                       ["截屏 2026-11-11.png", "Screen Recording.mov",
                        "Bildschirmfoto 2026-11-11.png", "Capture d’écran 2026-11-11.png"])
        XCTAssertEqual(captures.items.count, 4)
        XCTAssertEqual(captures.inaccessibleFolders, 0)
        let media = ScreenshotCatalog.scan(folders: [root], includeAllMedia: true)
        XCTAssertEqual(media.items.count, 5)
        XCTAssertEqual(media.items.filter { $0.kind == .movie }.count, 1)
    }

    func testIncomingProbeReadsFreshMetadataAndRejectsRemovedOrLinkedFiles() throws {
        let fm = FileManager.default
        let fixture = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = fixture.appendingPathComponent("watched", isDirectory: true)
        let child = root.appendingPathComponent("child", isDirectory: true)
        let outside = fixture.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: child, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: fixture) }
        let rewritten = root.appendingPathComponent("Screenshot rewritten.png")
        let removed = root.appendingPathComponent("Screenshot removed.png")
        let replaced = root.appendingPathComponent("Screenshot replaced.png")
        let escaped = child.appendingPathComponent("Screenshot escaped.png")
        for url in [rewritten, removed, replaced, escaped] { try Data([1]).write(to: url) }
        let initial = ScreenshotCatalog.scan(folders: [root], includeAllMedia: false).items.map {
            IncomingFile(url: $0.url, modified: $0.modified, size: Int64($0.size))
        }
        try Data([1, 2, 3]).write(to: rewritten)
        try fm.removeItem(at: removed)
        try fm.removeItem(at: replaced)
        try fm.createSymbolicLink(at: replaced, withDestinationURL: rewritten)
        try fm.moveItem(at: child, to: outside)
        try fm.createSymbolicLink(at: child, withDestinationURL: outside)
        let confirmed = try ScreenshotCatalog.recheckIncoming(initial, in: [root])
        XCTAssertEqual(confirmed.map { $0.url.lastPathComponent }, [rewritten.lastPathComponent])
        XCTAssertEqual(confirmed.first?.size, 3)
    }

    func testIncomingProbeMatchesFullScanForFilesystemHiddenFilesAndParents() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        var hiddenParent = root.appendingPathComponent("Hidden Folder", isDirectory: true)
        try fm.createDirectory(at: hiddenParent, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        var hiddenFile = root.appendingPathComponent("Screenshot hidden.png")
        let nested = hiddenParent.appendingPathComponent("Screenshot nested.png")
        let visible = root.appendingPathComponent("Screenshot visible.png")
        for url in [hiddenFile, nested, visible] { try Data([1]).write(to: url) }
        var attributes = URLResourceValues()
        attributes.isHidden = true
        try hiddenFile.setResourceValues(attributes)
        try hiddenParent.setResourceValues(attributes)
        for item in [hiddenFile, hiddenParent] {
            let fresh = URL(fileURLWithPath: item.path)
            XCTAssertEqual(try fresh.resourceValues(forKeys: [.isHiddenKey]).isHidden, true)
        }
        XCTAssertEqual(ScreenshotCatalog.scan(folders: [root], includeAllMedia: false).items.map(\.name),
                       [visible.lastPathComponent])
        let eligible = try ScreenshotCatalog.probeIncoming(paths: [hiddenFile.path, nested.path, visible.path], in: [root])
        XCTAssertEqual(eligible.map { $0.url.lastPathComponent }, [visible.lastPathComponent])
    }

    func testRelativeDatesUseLocalCalendarWithExclusiveEnd() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let parser = ISO8601DateFormatter()
        let now = try XCTUnwrap(parser.date(from: "2026-11-04T12:00:00Z"))

        func matches(_ query: String, _ timestamp: String) throws -> Bool {
            let date = try XCTUnwrap(parser.date(from: timestamp))
            let item = ScreenshotMedia(url: URL(fileURLWithPath: "/tmp/Screenshot.png"), date: date,
                                       modified: date, size: 1, kind: .image, needsCloudAccess: false)
            return ScreenshotQuery(query, calendar: calendar, now: now).matchesMetadata(item)
        }

        XCTAssertFalse(try matches("date:last week", "2026-10-26T03:59:59Z"))
        XCTAssertTrue(try matches("date:last week", "2026-10-26T04:00:00Z"))
        XCTAssertTrue(try matches("日期：上週", "2026-11-02T04:59:59Z"))
        XCTAssertFalse(try matches("日期：上周", "2026-11-02T05:00:00Z"))
        XCTAssertTrue(try matches("date:this week", "2026-11-02T05:00:00Z"))
        XCTAssertTrue(try matches("上个月", "2026-11-01T03:59:59Z"))
        XCTAssertFalse(try matches("date:last month", "2026-11-01T04:00:00Z"))
        XCTAssertTrue(try matches("日期:去年", "2026-01-01T04:59:59Z"))
        XCTAssertFalse(try matches("date:last year", "2026-01-01T05:00:00Z"))
    }

    func testChineseAndEnglishQueryFieldsAndDates() {
        let calendar = Calendar(identifier: .gregorian)
        let day = calendar.date(from: DateComponents(year: 2026, month: 11, day: 11, hour: 14))!
        let item = ScreenshotMedia(url: URL(fileURLWithPath: "/tmp/截屏 设置预览.png"), date: day, modified: day,
                                   size: 42, kind: .image, needsCloudAccess: false)
        let query = ScreenshotQuery("名称：设置预览 text: \"Keylane Search\" 日期:2026-11-11", calendar: calendar, now: day)
        XCTAssertTrue(query.matchesMetadata(item))
        XCTAssertEqual(query.text, "Keylane Search")
        XCTAssertTrue(ScreenshotQuery("date:today", calendar: calendar, now: day).matchesMetadata(item))
        XCTAssertTrue(ScreenshotQuery("2026-11", calendar: calendar, now: day).matchesMetadata(item))
        XCTAssertTrue(ScreenshotQuery("date:2026/11/11", calendar: calendar, now: day).matchesMetadata(item))
        XCTAssertTrue(ScreenshotQuery("date:2026 name:设置", calendar: calendar, now: day).matchesMetadata(item))
        XCTAssertFalse(ScreenshotQuery("date:2026//11 name:设置", calendar: calendar, now: day).matchesMetadata(item))
        XCTAssertFalse(ScreenshotQuery("date:2026-11-12", calendar: calendar, now: day).matchesMetadata(item))
        XCTAssertFalse(ScreenshotQuery("date:2026-99", calendar: calendar, now: day).matchesMetadata(item))
        XCTAssertFalse(ScreenshotQuery("name:无关", calendar: calendar, now: day).matchesMetadata(item))
    }
}

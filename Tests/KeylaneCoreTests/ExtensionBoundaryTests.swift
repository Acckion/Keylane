import XCTest
@testable import KeylaneCore

final class ExtensionBoundaryTests: XCTestCase {
    func testHelperMappingIsCheckedBeforeAnyRegistration() throws {
        let base: [(Int32, Int32)] = [(3, 0), (6, 1), (8, 2), (9, 3)]
        let extended = base + [(11, 4)]
        let owned: Set<Int32> = [3, 6, 8, 9, 11]
        var registered: [Int32] = []
        func apply(_ plan: [(Int32, Int32)], ownership: Bool = false) throws {
            try MacOSOwnedHelperProcess.installMappings(plan, owned: owned, hasOwnership: ownership) {
                _, target in registered.append(target)
            }
        }
        XCTAssertThrowsError(try apply(extended))
        XCTAssertThrowsError(try apply(base, ownership: true))
        XCTAssertThrowsError(try apply(base + [(11, 5)], ownership: true))
        XCTAssertThrowsError(try apply(base + [(11, 3)], ownership: true))
        XCTAssertThrowsError(try apply(base + [(9, 4)], ownership: true))
        XCTAssertThrowsError(try apply(base + [(12, 4)], ownership: true))
        XCTAssertThrowsError(try apply([(6, 0), (8, 1), (9, 2), (11, 3), (3, 4)], ownership: true))
        XCTAssertTrue(registered.isEmpty)
        try apply(base)
        try apply(extended, ownership: true)
        XCTAssertEqual(registered, [0, 1, 2, 3, 0, 1, 2, 3, 4])
    }

    private typealias Action = MacOSReviewedDesktopAction
    private func action(_ kind: Action.Kind, target: String? = nil, text: String? = nil) -> Action {
        Action(kind: kind, target: target, text: text, application: nil, html: nil, concealed: nil)
    }

    func testFileDeliveryRequiresCurrentSelection() throws {
        let token = "/selection/" + UUID().uuidString
        let file = try XCTUnwrap(URL(string: "file:///synthetic/one"))
        let other = try XCTUnwrap(URL(string: "file:///synthetic/two"))
        for kind: Action.Kind in [.open, .openWith, .reveal, .preview, .trash, .copy, .paste] {
            let request = action(kind, target: token)
            XCTAssertTrue(request.permitsDelivery(to: file) { $0 == token ? file : nil })
            XCTAssertFalse(request.permitsDelivery(to: file) { _ in nil })
            XCTAssertFalse(request.permitsDelivery(to: file) { _ in other })
            XCTAssertFalse(request.permitsDelivery(to: nil) { _ in nil })
        }
    }

    func testDeliveryRechecksSelectionAndFileIdentity() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: folder) }
        let file = folder.appendingPathComponent("selected")
        let other = folder.appendingPathComponent("other")
        try Data([1]).write(to: file)
        try Data([2]).write(to: other)

        var selection = MacOSReviewedFileSelection()
        var deliveries: [URL] = []
        func select() throws -> Action {
            let ref = try XCTUnwrap(selection.replace(field: "file", picks: [file])?.first)
            return action(.reveal, target: ref.token)
        }
        func attempt(_ request: Action, to url: URL) {
            guard request.permitsDelivery(to: url, resolveFile: selection.resolve(token:)) else { return }
            deliveries.append(url)
        }

        let first = try select()
        attempt(first, to: file)
        XCTAssertEqual(deliveries, [file])
        deliveries.removeAll()
        attempt(first, to: other)
        let second = try select()
        attempt(first, to: file) // Reselecting the same file invalidates the old token.
        XCTAssertTrue(deliveries.isEmpty)
        attempt(second, to: file)
        XCTAssertEqual(deliveries, [file])

        // Keep the original inode alive while replacing the file at the same URL.
        try manager.moveItem(at: file, to: folder.appendingPathComponent("original"))
        try manager.moveItem(at: other, to: file)
        deliveries.removeAll()
        attempt(second, to: file)
        XCTAssertTrue(deliveries.isEmpty)
        let fresh = try select()
        attempt(fresh, to: file)
        XCTAssertEqual(deliveries, [file])
        deliveries.removeAll()
        selection.retire()
        attempt(fresh, to: file)
        XCTAssertTrue(deliveries.isEmpty)
    }

    func testDesktopDeliveryRejectsInconsistentPayloads() throws {
        let web = try XCTUnwrap(URL(string: "https://example.invalid/page"))
        func unexpected(_ token: String) -> URL? { XCTFail("Unexpected file resolution"); return nil }
        let browser = action(.browser, target: web.absoluteString)
        XCTAssertTrue(browser.permitsDelivery(to: web, resolveFile: unexpected))
        XCTAssertFalse(browser.permitsDelivery(to: web.appendingPathComponent("other"), resolveFile: unexpected))
        XCTAssertFalse(action(.clear, text: "invalid").permitsDelivery(to: nil, resolveFile: unexpected))
        let copy = action(.copy, text: "sample")
        XCTAssertTrue(copy.permitsDelivery(to: nil, resolveFile: unexpected))
        XCTAssertFalse(copy.permitsDelivery(to: web, resolveFile: unexpected))
    }
}

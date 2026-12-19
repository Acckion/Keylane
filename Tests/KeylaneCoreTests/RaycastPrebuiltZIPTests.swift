#if KEYLANE_LOCAL_STORE_TEST
import Foundation
import XCTest
import zlib
@testable import KeylaneCore

final class RaycastPrebuiltZIPTests: XCTestCase {
    private let inbox = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
    private let fm = FileManager.default

    override func setUpWithError() throws {
        try fm.createDirectory(at: inbox, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try fm.removeItem(at: inbox)
    }

    private func fixture(wrapper: String = "", extra: [String] = [], link: Bool = false) -> Data {
        Self.archive(wrapper: wrapper, extra: extra, link: link)
    }

    static func archive(wrapper: String = "", extra: [String] = [], link: Bool = false, program: String? = nil) -> Data {
        var body = Data(), index = Data()
        let manifest = program != nil
            ? #"{"name":"fixture","title":"Fixture","author":"team","commands":[{"name":"show","title":"Show","mode":"no-view"}]}"#
            : #"{"name":"demo","commands":[{"name":"show","title":"Show"}]}"#
        let paths = ["package.json", "show.js", "assets/sample.txt"] + extra
        func word(_ value: Int, _ length: Int = 2) -> Data {
            Data((0..<length).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) })
        }
        for path in paths {
            let offset = body.count
            let name = Data((wrapper + path).utf8)
            let plain = Data((path == "package.json" ? manifest : (path == "show.js" ? program ?? "ok" : "ok")).utf8)
            let crc = plain.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count)) }
            let deflated = program == nil && path == "show.js"
            // Raw DEFLATE for the two bytes "ok", with a signed data descriptor.
            let payload = deflated ? Data([0xcb, 0xcf, 0x06, 0x00]) : plain
            let fields = word(Int(crc), 4) + word(payload.count, 4) + word(plain.count, 4)
            let header = word(20) + word(deflated ? 8 : 0) + word(deflated ? 8 : 0) + word(0, 4)
            let lengths = word(name.count) + word(0)
            body += word(0x04034b50, 4) + header
            body += deflated ? Data(count: 12) : fields
            body += lengths + name + payload
            if deflated { body += word(0x08074b50, 4) + fields }
            index += word(0x02014b50, 4) + word(0x0314) + header + fields
            index += lengths + Data(count: 6)
            index += word(link && deflated ? 0xa0000000 : 0x80000000, 4) + word(offset, 4) + name
        }
        var end = word(0x06054b50, 4) + word(0, 4) + word(paths.count) + word(paths.count)
        end += word(index.count, 4) + word(body.count, 4) + word(0)
        return body + index + end
    }

    func testWrappedAndFlatArchivesPreserveExistingInstall() throws {
        for wrapper in ["", "extension/"] {
            let target = inbox.appendingPathComponent("demo")
            let data = fixture(wrapper: wrapper)
            let item = try RaycastPrebuiltZIP.install(data, slug: "demo", into: inbox)
            XCTAssertEqual(item.commands, ["show"])
            for file in ["show.js", "assets/sample.txt"] {
                XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent(file)), Data("ok".utf8))
            }
            let command = target.appendingPathComponent("show.js")
            try Data("existing".utf8).write(to: command)
            XCTAssertThrowsError(try RaycastPrebuiltZIP.install(data, slug: "demo", into: inbox))
            XCTAssertEqual(try Data(contentsOf: command), Data("existing".utf8))
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: inbox.path), ["demo"])
            try fm.removeItem(at: target)
        }
    }

    func testRejectsBeforePublicationAndCleansScratch() throws {
        XCTAssertThrowsError(try RaycastPrebuiltZIP.install(fixture(), slug: "other", into: inbox))
        var corrupt = fixture()
        corrupt[30 + "package.json".utf8.count + 3] ^= 1
        var mismatch = fixture()
        mismatch[30] ^= 1
        let badNames = ["../outside", "/absolute", "assets/../escape", "x\\escape", "assets//x",
                        "assets/./x", "SHOW.js", "show.js", "src/other.js", "../\u{301}outside"]
        let invalid = badNames.map { fixture(extra: [$0]) } + [fixture(link: true), corrupt, mismatch, Data()]
        for data in invalid {
            XCTAssertThrowsError(try RaycastPrebuiltZIP.install(data, slug: "demo", into: inbox))
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: inbox.path), [])
        }
    }
}
#endif

#if KEYLANE_LOCAL_STORE_TEST
import Foundation
import XCTest
@testable import KeylaneCore

final class LocalStoreTextArgumentsTests: XCTestCase {
    private func sample(_ fields: String, mode: String = "view") throws
        -> (RaycastStoreSource, RaycastExtensionManifest, MacOSReviewedRaycastCommand.Entry) {
        let slug = "local-args"
        let source = try RaycastStoreSource(slug: slug, catalog: .init(revision: String(repeating: "a", count: 40), slugs: [slug]))
        let data = Data("""
        {"name":"local-args","author":"demo","title":"Example","platforms":["macOS"],
         "commands":[{"name":"run","mode":"\(mode)","title":"Run","arguments":[\(fields)],"capabilities":["clipboard.write"]}]}
        """.utf8)
        let api = "1.104.24"
        let manifest = try MacOSReviewedRaycastCommand.manifest(data: data, files: ["src/run.ts"], source: source, apiVersion: api)
        let entries = try MacOSReviewedRaycastCommand.buildEntries(for: source, apiVersion: api, manifest: manifest)
        return (source, manifest, try XCTUnwrap(entries.first))
    }

    func testArgumentAdmissionUsesTheSelectedEntry() throws {
        let required = #"{"name":"query","type":"text","required":true}"#
        let optional = #"{"name":"extra","type":"text","required":false}"#
        for mode in ["view", "no-view"] {
            let (source, manifest, entry) = try sample(required + "," + optional, mode: mode)
            let id = entry.commandID
            XCTAssertEqual(entry.capabilities, mode == "view" ? [MacOSReviewedViewSession.capability, "desktop.applications.read", "desktop.applications.launch", "navigation.close", "cache.write", "oauth.authorize", "storage.request", "files.assets.read", "runtime.short-timers", "command.launch", "feedback.toast", "clipboard.write", "clipboard.read", "clipboard.paste"] : ["navigation.close", "files.support.write", "oauth.authorize", "storage.request", "files.assets.read", "runtime.short-timers", "command.launch", "feedback.toast", "clipboard.write", "clipboard.read", "clipboard.paste"])
            XCTAssertNil(MacOSReviewedRaycastCommand.entry(forCommandID: id))
            let trusted = RaycastStoreTrustedDescription(extensionID: source.slug, manifest: manifest,
                requiredCapabilities: entry.capabilities, localArguments: [id: entry])
            XCTAssertTrue(MacOSExtensionRunAdmission.supports(commandID: id, trusted: trusted))
            let installation = RaycastStoreInstallation(id: UUID(), source: source, generation: 1, manifest: manifest,
                enabled: true, localArguments: trusted.localArguments)
            let action = try XCTUnwrap(installation.argumentEntry(id))
            XCTAssertEqual(action.argumentCount, 1...2)
            XCTAssertEqual(action.namedArguments(["0"]), ["query": "0"])
            XCTAssertEqual(action.namedArguments(["a b", "0"]), ["query": "a b", "extra": "0"])
            XCTAssertNil(action.namedArguments([]))
            XCTAssertNil(action.namedArguments(["1", "2", "3"]))
            func launch(_ values: [String: String]) throws -> [String: String] {
                try MacOSExtensionRunAdmission.launchContext(commandID: id, trusted: trusted, snapshot: .init(), arguments: values).arguments
            }
            XCTAssertEqual(try launch(["query": "0"]), ["query": "0"])
            for invalid: [String: String] in [[:], ["extra": "x"], ["spoof": "x"], ["query": " "],
                                             ["query": "x\0"], ["query": String(repeating: "é", count: 129)]] {
                XCTAssertThrowsError(try launch(invalid))
            }
            let forged = RaycastStoreTrustedDescription(extensionID: source.slug, manifest: manifest,
                requiredCapabilities: entry.capabilities.union(["clipboard.history.read"]), localArguments: [id: entry])
            XCTAssertFalse(MacOSExtensionRunAdmission.supports(commandID: id, trusted: forged))
            let unsigned = RaycastStoreTrustedDescription(extensionID: source.slug, manifest: manifest, requiredCapabilities: entry.capabilities)
            XCTAssertFalse(MacOSExtensionRunAdmission.supports(commandID: id, trusted: unsigned))
        }
        let (_, _, single) = try sample(optional)
        XCTAssertTrue(single.promptsForLocalText)
        XCTAssertEqual(single.namedArguments([]), [:])
        XCTAssertEqual(single.namedArguments(["hello world"]), ["extra": "hello world"])
    }

    func testRejectsAmbiguousAndUnsupportedDeclarations() throws {
        let field = #"{"name":"query","type":"text","required":true}"#
        for invalid in [field + "," + field, field.replacingOccurrences(of: "true", with: "false") + "," + field,
                        #"{"name":"q","type":"text"}"#, field.replacingOccurrences(of: "text", with: "password"),
                        Array(repeating: field, count: 17).joined(separator: ",")] {
            XCTAssertThrowsError(try sample(invalid))
        }
        for name in ["", "__proto__", "constructor", "prototype", "two words", String(repeating: "x", count: 65)] {
            XCTAssertThrowsError(try sample(field.replacingOccurrences(of: "query", with: name)))
        }
    }
}
#endif

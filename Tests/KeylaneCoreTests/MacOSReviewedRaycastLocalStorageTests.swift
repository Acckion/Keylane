import CryptoKit
import Foundation
import KeylaneBootstrapWire
import XCTest
@testable import KeylaneCore

final class MacOSReviewedRaycastLocalStorageTests: XCTestCase {
    func testOAuthEnvelopeRequiresKeyAndBindsInstallation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID(), other = UUID()
        let first = ticket(id, generation: 1), next = ticket(id, generation: 2)
        let key = SymmetricKey(size: .bits256)
        let store = MacOSReviewedRaycastStorage(root: root) { _ in key }
        let missing = MacOSReviewedRaycastStorage(root: root)
        let token = #"{"accessToken":"synthetic-secret","updatedAt":"2026-01-01T00:00:00Z"}"#
        let data = try JSONEncoder().encode([["oauth1:0061", token], ["0062", "b1"]])
        XCTAssertThrowsError(try missing.write(cache: nil, localStorage: data, for: first))
        XCTAssertThrowsError(try MacOSReviewedRaycastLocalStorage(root: root).write(data, for: first))
        try store.write(cache: nil, localStorage: data, for: first)
        try store.write(cache: Data("[]".utf8), localStorage: nil, for: first)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first)
        let envelope = try JSONDecoder().decode([String: Data].self, from: Data(contentsOf: file))
        XCTAssertNil(envelope["localStorage"])
        XCTAssertNil(try XCTUnwrap(envelope["sealedStorage"]).range(of: Data("synthetic-secret".utf8)))
        XCTAssertNil(try missing.read(for: next, cache: true, localStorage: false).localStorage)
        XCTAssertThrowsError(try missing.read(for: next, cache: false, localStorage: true))
        let wrong = MacOSReviewedRaycastStorage(root: root) { _ in SymmetricKey(size: .bits256) }
        XCTAssertThrowsError(try wrong.read(for: next, cache: false, localStorage: true))
        let digest = MacOSExtensionBuild.hash(Data(other.uuidString.utf8))
        try FileManager.default.copyItem(at: file, to: root.appendingPathComponent("storage-\(digest).json"))
        XCTAssertThrowsError(try store.read(for: ticket(other, generation: 1), cache: false, localStorage: true))
        for bad in [Data(repeating: 65, count: 32769), Data(#"[["oauth1:0061","{}"]]"#.utf8)] {
            XCTAssertThrowsError(try store.write(cache: nil, localStorage: bad, for: next))
        }
        let reopened = MacOSReviewedRaycastStorage(root: root) { _ in key }
        XCTAssertEqual(try reopened.read(for: next, cache: false, localStorage: true).localStorage,
                       String(decoding: data, as: UTF8.self))
        try reopened.write(cache: nil, localStorage: Data("[]".utf8), for: next)
        XCTAssertEqual(try missing.read(for: next, cache: false, localStorage: true).localStorage, "[]")
        try reopened.write(cache: nil, localStorage: data, for: next)
        try reopened.remove(installationID: id)
        XCTAssertEqual(try missing.read(for: next, cache: false, localStorage: true).localStorage, "[]")
    }

    func testLocalStoragePersistsAcrossGenerationsAndIsIsolatedFromOtherStores() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        let storage = MacOSReviewedRaycastLocalStorage(root: directory)
        let installation = UUID()
        let initial = ticket(installation, generation: 1)
        XCTAssertEqual(try storage.read(for: initial), "[]")
        let snapshot = Data(#"[["006b","n8000000000000000"],["d800","sd801"]]"#.utf8)
        try storage.write(snapshot, for: initial)

        let reopened = MacOSReviewedRaycastLocalStorage(root: directory)
        let nextGeneration = ticket(installation, generation: 2)
        XCTAssertEqual(Data(try reopened.read(for: nextGeneration).utf8), snapshot)
        XCTAssertEqual(try reopened.read(for: ticket(UUID(), generation: 1)), "[]")
        XCTAssertEqual(try MacOSReviewedRaycastCache(root: directory).read(for: nextGeneration), "[]")
        XCTAssertThrowsError(try reopened.write(Data(#"[["006b","b1"],["006b","b0"]]"#.utf8), for: nextGeneration))
        XCTAssertEqual(Data(try reopened.read(for: nextGeneration).utf8), snapshot)
        try reopened.remove(installationID: installation)
        XCTAssertEqual(try reopened.read(for: nextGeneration), "[]")
    }

    func testAtomicDualWritePreservesLegacyDataAndRejectsPartialCommit() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        let id = UUID()
        let initial = ticket(id, generation: 1)
        let legacy = Data(#"[["006b","b1"]]"#.utf8)
        try MacOSReviewedRaycastLocalStorage(root: directory).write(legacy, for: initial)
        let store = MacOSReviewedRaycastStorage(root: directory)
        let first = try store.read(for: initial, cache: true, localStorage: true)
        XCTAssertEqual(first.cache, "[]")
        XCTAssertEqual(first.localStorage, String(decoding: legacy, as: UTF8.self))

        let cache = try JSONEncoder().encode([[#"["","key"]"#, "value"]])
        let local = Data(#"[["006b","b0"]]"#.utf8)
        try store.write(cache: cache, localStorage: local, for: initial)
        let reopened = MacOSReviewedRaycastStorage(root: directory)
        let next = ticket(id, generation: 2)
        XCTAssertThrowsError(try reopened.write(cache: Data("[]".utf8), localStorage: Data("null".utf8), for: next))
        let observed = try reopened.read(for: next, cache: true, localStorage: true)
        XCTAssertEqual(observed.cache, String(decoding: cache, as: UTF8.self))
        XCTAssertEqual(observed.localStorage, String(decoding: local, as: UTF8.self))
        XCTAssertNil(try reopened.read(for: next, cache: true, localStorage: false).localStorage)
        let unrelated = try reopened.read(for: ticket(UUID(), generation: 1), cache: true, localStorage: true)
        XCTAssertEqual(unrelated.cache, "[]")
        XCTAssertEqual(unrelated.localStorage, "[]")
        try reopened.remove(installationID: id)
        XCTAssertEqual(try reopened.read(for: next, cache: true, localStorage: true).localStorage, "[]")
    }

    func testSupportDirectorySnapshotRoundTripAndAtomicValidation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let storage = MacOSReviewedRaycastStorage(root: root)
        let encoder = JSONEncoder()
        let files = ["/support/empty/": Data(), "/support/implicit/old": Data([1]),
                     "/support/base/": Data(), "/support/base/file": Data()]
        try storage.write(cache: nil, localStorage: nil, supportFiles: encoder.encode(files),
                          for: ticket(id, generation: 1))
        let next = ticket(id, generation: 2)
        let reopened = MacOSReviewedRaycastStorage(root: root)
        let invalid: [[String: Data]] = [
            ["/support/": Data()], ["/support/../": Data()], ["/support/a//": Data()],
            ["/support/a/": Data([1])], ["/support/a": Data(), "/support/a/": Data()],
            ["/support/file": Data(), "/support/file/x/": Data()],
            Dictionary(uniqueKeysWithValues: (0..<33).map { ("/support/d\($0)/", Data()) })
        ]
        for map in invalid {
            XCTAssertThrowsError(try reopened.write(cache: nil, localStorage: nil,
                                                     supportFiles: encoder.encode(map), for: next))
        }
        XCTAssertEqual(try reopened.read(for: next, cache: false, localStorage: false, support: true).supportFiles, files)
        XCTAssertNil(try reopened.read(for: next, cache: false, localStorage: false).supportFiles)
        XCTAssertEqual(try reopened.read(for: ticket(UUID(), generation: 1), cache: false,
                                         localStorage: false, support: true).supportFiles, [:])
    }

    func testSupportMetadataFollowsFilesAndRejectsOrphanedUpdatesAtomically() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = UUID()
        let store = MacOSReviewedRaycastStorage(root: directory)
        let path = "/support/data.txt"
        let files = try JSONEncoder().encode([path: Data("initial".utf8)])
        let attributes = SupportFileAttributes(mode: 0o640, atimeMs: 1, mtimeMs: 2, ctimeMs: 3, birthtimeMs: 1)
        let local = Data(#"[["006b","b0"]]"#.utf8)
        try store.write(cache: nil, localStorage: local, supportFiles: files,
                        supportMetadata: [path: attributes], for: ticket(id, generation: 1))
        let next = ticket(id, generation: 2)
        XCTAssertThrowsError(try store.write(cache: nil, localStorage: Data("[]".utf8),
                                             supportMetadata: [path: attributes], for: next))
        XCTAssertThrowsError(try store.write(cache: nil, localStorage: Data("[]".utf8), supportFiles: files,
                                             supportMetadata: ["/support/missing": attributes], for: next))
        let saved = try store.read(for: next, cache: false, localStorage: true, support: true)
        XCTAssertEqual(saved.localStorage, String(decoding: local, as: UTF8.self))
        XCTAssertEqual(saved.supportMetadata?[path]?.mode, 0o640)
        XCTAssertEqual(saved.supportMetadata?[path]?.mtimeMs, 2)
        XCTAssertNil(try store.read(for: next, cache: false, localStorage: true).supportMetadata)
        try store.write(cache: nil, localStorage: nil, supportFiles: files, for: next)
        XCTAssertNil(try store.read(for: next, cache: false, localStorage: false, support: true).supportMetadata)
    }

    func testSupportFilesAreScopedAndShareTheStorageTransaction() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = UUID()
        let original = ticket(id, generation: 1)
        let store = MacOSReviewedRaycastStorage(root: directory)
        let initial = ["/support/data.txt": Data("initial".utf8)]
        let local = Data(#"[["006b","b0"]]"#.utf8)
        try store.write(cache: nil, localStorage: local, supportFiles: JSONEncoder().encode(initial), for: original)

        let reopened = ticket(id, generation: 2)
        for path in ["/assets/wrong", "/support/../wrong", "/support//wrong", "/outside"] {
            let invalid = try JSONEncoder().encode([path: Data("wrong".utf8)])
            XCTAssertThrowsError(try store.write(cache: nil, localStorage: Data("[]".utf8), supportFiles: invalid, for: reopened))
        }
        let scoped = try store.read(for: reopened, cache: false, localStorage: true, support: true)
        XCTAssertEqual(scoped.localStorage, String(decoding: local, as: UTF8.self))
        XCTAssertEqual(scoped.supportFiles, initial)
        XCTAssertNil(try store.read(for: reopened, cache: false, localStorage: false).supportFiles)
        XCTAssertEqual(try store.read(for: ticket(UUID(), generation: 1), cache: false, localStorage: false, support: true).supportFiles, [:])
        try store.remove(installationID: id)
        XCTAssertEqual(try store.read(for: reopened, cache: false, localStorage: false, support: true).supportFiles, [:])
    }

    private func ticket(_ id: UUID, generation: UInt64) -> StoreGuestRunTicket {
        let installation = StoreRuntimeBridge.Installation(id: id.uuidString, generation: generation)
        let receipt = StoreRuntimeBridge.Receipt(
            provenance: .init(installation: installation, entry: "src/main.js", projectDigest: "", runtimeDigest: ""),
            artifactDigest: ""
        )
        return StoreGuestRunTicket(id: UUID(), profileID: UUID(), installation: installation, receipt: receipt,
                                   commandID: "local-storage-test",
                                   capabilities: [MacOSReviewedRaycastLocalStorage.capability],
                                   launchContext: .init(), liveLease: { true })
    }
}

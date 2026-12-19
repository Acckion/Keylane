import Foundation
import XCTest
import os

@testable import KeylaneCore

final class CachePersistenceContractTests: XCTestCase {
  @MainActor func testSyntheticGuestCommitIsolationAndRetirement() throws {
    let env = ProcessInfo.processInfo.environment
    guard let bundle = env["CACHE_HOST_BUNDLE"], let helper = env["CACHE_HOST_HELPER"] else {
      throw XCTSkip("synthetic fixture required")
    }
    let source = try String(contentsOfFile: bundle, encoding: .utf8)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "keylane-cache-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = MacOSReviewedRaycastStorage(root: root)
    let idA = UUID()
    let idB = UUID()
    let lease1 = OSAllocatedUnfairLock(initialState: true)
    let lease2 = OSAllocatedUnfairLock(initialState: true)
    let grants: Set<String> = [
      MacOSReviewedRaycastCache.capability, MacOSReviewedRaycastLocalStorage.capability,
    ]
    func ticket(
      _ id: UUID, _ generation: UInt64, _ lease: OSAllocatedUnfairLock<Bool>, _ caps: Set<String>
    ) -> StoreGuestRunTicket {
      let install = StoreRuntimeBridge.Installation(id: id.uuidString, generation: generation)
      let receipt = StoreRuntimeBridge.Receipt(
        provenance: .init(
          installation: install, entry: "src/cache-fixture.js", projectDigest: "", runtimeDigest: ""
        ), artifactDigest: "")
      return StoreGuestRunTicket(
        id: UUID(), profileID: UUID(), installation: install, receipt: receipt,
        commandID: "synthetic-cache", capabilities: caps, launchContext: .init(), macOSLease: lease,
        liveLease: { lease.withLock { $0 } })
    }
    func run(mode: String, cache: String, local: String) throws -> MacOSNoViewCapabilities.Response
    {
      let req: [String: Any] = [
        "source": source, "arguments": ["mode": mode], "preferences": [:], "toast": false,
        "clipboard": false, "cacheSnapshot": cache, "localStorageSnapshot": local,
      ]
      let output = try MacOSOwnedHelperProcess().run(
        helper: URL(fileURLWithPath: helper), input: JSONSerialization.data(withJSONObject: req),
        timeout: .seconds(5), outputLimit: 192 * 1024)
      return try JSONDecoder().decode(MacOSNoViewCapabilities.Response.self, from: output)
    }
    let a1 = ticket(idA, 1, lease1, grants)
    XCTAssertTrue(a1.consumeForStart())
    let initial = try store.read(for: a1, cache: true, localStorage: true)
    XCTAssertEqual(initial.cache, "[]")
    XCTAssertEqual(initial.localStorage, "[]")
    let write = try run(
      mode: "write", cache: try XCTUnwrap(initial.cache), local: try XCTUnwrap(initial.localStorage)
    )
    XCTAssertTrue(write.effects.isEmpty)
    let cache = try XCTUnwrap(write.cache)
    let local = try XCTUnwrap(write.localStorage)
    try a1.commitMacOSEffects(grants) {
      try store.write(cache: cache, localStorage: local, for: a1)
    }
    let b = ticket(idB, 1, OSAllocatedUnfairLock(initialState: true), grants)
    XCTAssertTrue(b.consumeForStart())
    let other = try store.read(for: b, cache: true, localStorage: true)
    XCTAssertEqual(other.cache, "[]")
    XCTAssertEqual(other.localStorage, "[]")
    let a2 = ticket(idA, 2, lease2, grants)
    XCTAssertTrue(a2.consumeForStart())
    let reopened = MacOSReviewedRaycastStorage(root: root)
    let loaded = try reopened.read(for: a2, cache: true, localStorage: true)
    XCTAssertEqual(loaded.cache, String(decoding: cache, as: UTF8.self))
    XCTAssertEqual(loaded.localStorage, String(decoding: local, as: UTF8.self))
    let read = try run(
      mode: "read", cache: try XCTUnwrap(loaded.cache), local: try XCTUnwrap(loaded.localStorage))
    XCTAssertNil(read.cache)
    XCTAssertNil(read.localStorage)
    XCTAssertTrue(read.effects.isEmpty)
    let changed = try JSONEncoder().encode([[#"["fixture","new"]"#, "replacement"]])
    XCTAssertThrowsError(
      try a2.commitMacOSEffects(grants) {
        try reopened.write(cache: changed, localStorage: Data("null".utf8), for: a2)
      })
    let afterInvalid = try reopened.read(for: a2, cache: true, localStorage: true)
    XCTAssertEqual(afterInvalid.cache, loaded.cache)
    XCTAssertEqual(afterInvalid.localStorage, loaded.localStorage)
    lease1.withLock { $0 = false }
    XCTAssertThrowsError(
      try a1.commitMacOSEffects(grants) {
        try reopened.write(cache: changed, localStorage: nil, for: a1)
      })
    let noLocal = ticket(
      idA, 2, OSAllocatedUnfairLock(initialState: true), [MacOSReviewedRaycastCache.capability])
    XCTAssertTrue(noLocal.consumeForStart())
    XCTAssertThrowsError(
      try noLocal.commitMacOSEffects(grants) {
        try reopened.write(cache: changed, localStorage: local, for: noLocal)
      })
    let unchanged = try reopened.read(for: a2, cache: true, localStorage: true)
    XCTAssertEqual(unchanged.cache, loaded.cache)
    XCTAssertEqual(unchanged.localStorage, loaded.localStorage)
    try a2.commitMacOSEffects([MacOSReviewedRaycastCache.capability]) {
      try reopened.write(cache: changed, localStorage: nil, for: a2)
    }
    let updated = try reopened.read(for: a2, cache: true, localStorage: true)
    XCTAssertEqual(updated.cache, String(decoding: changed, as: UTF8.self))
    XCTAssertEqual(updated.localStorage, loaded.localStorage)
  }
}

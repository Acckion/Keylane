import Foundation
import JavaScriptCore
import XCTest
@testable import KeylaneCore

final class MacOSReviewedRaycastCacheTests: XCTestCase {
    #if KEYLANE_LOCAL_STORE_TEST
    func testTrialCacheMergesOnlyCommittedEditsAndRejectsOversizedSnapshots() throws {
        let context = try XCTUnwrap(JSContext())
        let script = MacOSReviewedRaycastCache.source(for: .tinycast)
        let result = context.evaluateScript(#"""
        const TextEncoder = class { encode(s) { return {length: unescape(encodeURIComponent(s)).length}; } };
        let stored = "[]", accept = true, calls = 0;
        globalThis.keylane = {cacheSnapshot: stored, updateCache: text => {
          if (!accept) return false;
          stored = text;
          return true;
        }};
        \#(script.replacingOccurrences(of: "export ", with: ""))
        const a = new Cache({capacity: 0}), b = new Cache();
        a.subscribe(() => calls++);
        a.set(0, false);
        b.set("peer", 42);
        a.set("next", "abc");
        const previous = stored;
        function refused(fn) { try { fn(); return false; } catch { return true; } }
        accept = false;
        const denied = refused(() => a.remove(0)) && refused(() => a.clear()) &&
          refused(() => a.set(0, "changed"));
        accept = true;
        const bounded = refused(() => a.set("large", "a".repeat(16385))) &&
          refused(() => a.set("wire", String.fromCharCode(0).repeat(6000)));
        denied && bounded && calls === 2 && a.get(0) === "false" && !a.has("peer") &&
          b.get("peer") === "42" && stored === previous && JSON.parse(stored).length === 3;
        """#)
        XCTAssertNil(context.exception, context.exception?.toString() ?? "")
        XCTAssertEqual(result?.toBool(), true)
    }

    func testLocalSubscriptionIdentityAndLiveIteration() throws {
        for profile in [MacOSNodeSemantics.node, .tinycast] {
            let context = try XCTUnwrap(JSContext())
            let script = MacOSReviewedRaycastCache.source(for: profile)
            let result = context.evaluateScript(#"""
            const TextEncoder = class { encode(s) { return {length: s.length}; } };
            globalThis.keylane = { cacheSnapshot: "[]", updateCache: () => true };
            \#(script.replacingOccurrences(of: "export ", with: ""))
            const first = new Cache(), peer = new Cache(), events = [];
            const repeat = () => events.push("repeat"), late = () => events.push("late");
            const { subscribe } = first;
            const stop = subscribe(() => { cancel(); subscribe(late); });
            const cancel = subscribe(() => events.push("cancelled"));
            const one = subscribe(repeat), two = subscribe(repeat);
            peer.subscribe(() => events.push("peer"));
            first.set("key", "value");
            stop(); one();
            first.remove("key");
            events.join(",");
            """#)
            XCTAssertNil(context.exception, context.exception?.toString() ?? "")
            XCTAssertEqual(result?.toString(), profile == .tinycast
                ? "repeat,late,late" : "repeat,repeat,peer,repeat,peer,late")
        }
    }
    #endif

    func testOversizedCacheValueCannotEvictExistingEntries() throws {
        let context = try XCTUnwrap(JSContext())
        context.exceptionHandler = { _, error in XCTFail(error?.toString() ?? "Cache script failed") }
        let result = context.evaluateScript(#"""
        const TextEncoder = class { encode(s) { return {length: unescape(encodeURIComponent(s)).length}; } };
        let writes = 0;
        globalThis.keylane = {cacheSnapshot: "[]", updateCache: () => { writes++; return true; }};
        \#(MacOSReviewedRaycastCache.source.replacingOccurrences(of: "export ", with: ""))
        const cache = new Cache({capacity: 4});
        const zero = new Cache({capacity: 0});
        cache.set("a", "中");
        cache.set("b", "B");
        const events = [];
        cache.subscribe((key, value) => events.push([key, value]));
        function rejected(write) {
          try { write(); } catch (error) { return error instanceof RangeError; }
          return false;
        }
        const preserved = rejected(() => cache.set("c", "💾X")) &&
          rejected(() => cache.set("a", "💾X")) && rejected(() => zero.set("b", "X")) &&
          writes === 2 && events.length === 0 && cache.has("a") && cache.has("b") && !cache.has("c");
        cache.set("c", "C");
        preserved && writes === 3 && !cache.has("a") && cache.get("b") === "B" && cache.get("c") === "C"
          && events.length === 2 && events[0][0] === "a" && events[0][1] === undefined
          && events[1][0] === "c" && events[1][1] === "C";
        """#)
        XCTAssertEqual(result?.toBool(), true)
    }

    func testDefaultNamespaceSharesNewEntriesButPreservesLegacySnapshots() throws {
        for legacy in [false, true] {
            let context = try XCTUnwrap(JSContext())
            context.exceptionHandler = { _, error in XCTFail(error?.toString() ?? "Cache script failed") }
            let result = context.evaluateScript(#"""
            const TextEncoder = class { encode(s) { return {length: unescape(encodeURIComponent(s)).length}; } };
            const legacy = \#(legacy);
            let writes = 0;
            const seed = legacy ? [[JSON.stringify(["","k"]), "old"], [JSON.stringify(["default","k"]), "other"]] : [];
            globalThis.keylane = {cacheSnapshot: JSON.stringify(seed), updateCache: () => { writes++; return true; }};
            \#(MacOSReviewedRaycastCache.source.replacingOccurrences(of: "export ", with: ""))
            const plain = new Cache(), named = new Cache({namespace:"default"});
            const fallback = new Cache({namespace:null, capacity:null});
            let events = 0;
            named.subscribe(() => events++);
            const untouched = writes === 0 && plain.namespace === "default" && fallback.capacity === 10485760;
            plain.set("k", "new");
            untouched && fallback.get("k") === "new" && named.get("k") === (legacy ? "other" : "new")
              && events === (legacy ? 0 : 1);
            """#)
            XCTAssertEqual(result?.toBool(), true, "legacy snapshot: \(legacy)")
        }
    }

    func testCacheUnsubscribeDuringSetSkipsPendingDelivery() throws {
        let context = try XCTUnwrap(JSContext())
        context.exceptionHandler = { _, error in XCTFail(error?.toString() ?? "Cache script failed") }
        let result = context.evaluateScript(#"""
        const TextEncoder = class { encode(s) { return {length: unescape(encodeURIComponent(s)).length}; } };
        let writes = 0;
        globalThis.keylane = {cacheSnapshot: "[]", updateCache: () => { writes++; return true; }};
        \#(MacOSReviewedRaycastCache.source.replacingOccurrences(of: "export ", with: ""))
        const { set, subscribe } = new Cache();
        const events = [];
        subscribe(() => {
          stop();
          if (writes === 1) subscribe(() => events.push("late"));
          throw new Error("subscriber failure");
        });
        const stop = subscribe(() => events.push("cancelled"));
        subscribe((k, v) => events.push(k + v));
        set("k", "1");
        set("k", "2");
        writes === 2 && events.join(",") === "k1,k2,late";
        """#)
        XCTAssertEqual(result?.toBool(), true)
    }

    func testCachePersistsAcrossGenerationsForOneInstallation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = MacOSReviewedRaycastCache(root: directory)
        let installation = UUID().uuidString
        let first = ticket(installation, generation: 1)
        XCTAssertEqual(try store.read(for: first), "[]")
        let snapshot = try JSONEncoder().encode([["[\"namespace\",\"key\"]", "值"]])
        try store.write(snapshot, for: first)
        let reopened = MacOSReviewedRaycastCache(root: directory)
        XCTAssertEqual(Data(try reopened.read(for: first).utf8), snapshot)
        XCTAssertEqual(Data(try reopened.read(for: ticket(installation, generation: 2)).utf8), snapshot)
        XCTAssertEqual(try reopened.read(for: ticket(UUID().uuidString, generation: 1)), "[]")
        try reopened.remove(installationID: try XCTUnwrap(UUID(uuidString: installation)))
        XCTAssertEqual(try reopened.read(for: first), "[]")
    }

    func testRejectsMalformedDuplicateAndOversizedSnapshots() throws {
        for entries in [
            [["not a tuple", "value"]],
            [["[\"\",\"key\"]", "one"], ["[\"\",\"key\"]", "two"]],
            [["[\"\",\"key\"]", String(repeating: "a", count: 16 * 1024 + 1)]],
        ] {
            let encoded = try JSONEncoder().encode(entries)
            XCTAssertThrowsError(try MacOSReviewedRaycastCache.validate(encoded))
        }
    }

    private func ticket(_ id: String, generation: UInt64) -> StoreGuestRunTicket {
        let installation = StoreRuntimeBridge.Installation(id: id, generation: generation)
        let receipt = StoreRuntimeBridge.Receipt(
            provenance: .init(installation: installation, entry: "src/main.js", projectDigest: "", runtimeDigest: ""),
            artifactDigest: ""
        )
        return StoreGuestRunTicket(id: UUID(), profileID: UUID(), installation: installation, receipt: receipt,
                                   commandID: "cache-test", capabilities: [MacOSReviewedRaycastCache.capability],
                                   launchContext: .init(), liveLease: { true })
    }
}

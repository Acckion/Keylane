import XCTest
import SQLite3
@testable import KeylaneCore

final class ContentRetryTests: XCTestCase {
    private func record(_ modified: Double = 1) -> FileIndexRecord {
        .init(path: "/fixture/doc.txt", name: "doc.txt", volume: "/", modified: modified, directory: false, symlink: false)
    }
    func testOneTimedRetryThenWaitsForFreshMetadataAndPermissionUsesEvents() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("index.sqlite")
        var db = try FileSearchIndex(url: url)
        try db.stageMetadata(record(), root: "/fixture", epoch: "c:one", contentSearch: true)
        let job = try XCTUnwrap(db.nextContentJob())
        let now = Date()
        try db.failContent(job, reason: .transient, now: now, jitter: 1)
        XCTAssertEqual(try XCTUnwrap(db.nextContentRetry()).timeIntervalSince(now), 60, accuracy: 0.001)
        XCTAssertNil(try db.nextContentJob(now: now))
        db = try FileSearchIndex(url: url)
        let retry = try XCTUnwrap(db.nextContentJob(now: now.addingTimeInterval(60)))
        XCTAssertGreaterThan(retry.revision, job.revision)
        try db.failContent(job, reason: .permission)
        XCTAssertNotNil(try db.nextContentRetry(), "Stale job cannot alter timed retry")
        try db.failContent(retry, reason: .transient, now: now, jitter: 1)
        XCTAssertTrue(try db.hasEventDeferredContent())
        XCTAssertNil(try db.nextContentRetry())
        XCTAssertFalse(try db.completeContent(retry, body: "late"))
        try db.stageMetadata(record(2), root: "/fixture", epoch: "c:changed", contentSearch: true)
        let fresh = try XCTUnwrap(db.nextContentJob())
        XCTAssertNotEqual(fresh.token, retry.token)
        try db.failContent(fresh, reason: .permission)
        try db.stageMetadata(record(2), root: "/fixture", epoch: "c:unrelated", contentSearch: true)
        XCTAssertNil(try db.nextContentRetry(), "Unchanged full scan should not wake a permission wait")
        try db.stageMetadata(record(2), root: "/fixture", epoch: "c:permission-event", contentSearch: true, wakeFromEvent: true)
        let woke = try XCTUnwrap(db.nextContentJob())
        XCTAssertEqual(woke.token, fresh.token)
        XCTAssertGreaterThan(woke.revision, fresh.revision)
        try db.failContent(fresh, reason: .permission)
        XCTAssertNotNil(try db.nextContentJob(), "Late failure must not overwrite newer permission wakeup")
    }
    func testRetainedBodyHiddenUntilRevalidatedAndEqualBodySkipsFTSWrite() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("index.sqlite")
        let db = try FileSearchIndex(url: url)
        var options = FileSearchOptions(roots: ["/fixture"]); options.ignorePatterns = []; options.contentSearch = true
        try db.stageMetadata(record(), root: "/fixture", epoch: "c:one", contentSearch: true)
        XCTAssertTrue(try db.completeContent(XCTUnwrap(db.nextContentJob()), body: "stablebody xy"))
        try db.stageMetadata(record(2), root: "/fixture", epoch: "c:two", contentSearch: true)
        XCTAssertTrue(try db.search("stablebody", options: options).isEmpty)
        XCTAssertTrue(try db.search("xy", options: options).isEmpty)
        XCTAssertEqual(try db.search("doc", options: options).count, 1)
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &raw), SQLITE_OK)
        defer { sqlite3_close(raw) }
        var q: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(raw, "SELECT body FROM files", -1, &q, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(q), SQLITE_ROW)
        XCTAssertEqual(String(cString: sqlite3_column_text(q, 0)), "stablebody xy", "Retain stored body for exact comparison, not for stale search")
        sqlite3_finalize(q)
        let writes = db.writeDiagnostics.contentWrites
        XCTAssertTrue(try db.completeContent(XCTUnwrap(db.nextContentJob()), body: "stablebody xy"), "Reuse still publishes newly valid matches")
        XCTAssertEqual(db.writeDiagnostics.contentWrites, writes)
        XCTAssertEqual(try db.search("stablebody", options: options).count, 1)
        XCTAssertEqual(try db.search("xy", options: options).count, 1)
        try db.stageMetadata(record(3), root: "/fixture", epoch: "c:three", contentSearch: true)
        let job = try XCTUnwrap(db.nextContentJob())
        try db.applyContent([.init(job: job, body: nil, failure: .permission)])
        XCTAssertTrue(try db.search("stablebody", options: options).isEmpty)
        XCTAssertThrowsError(try db.completeContent(job, body: "replacement", isCancelled: { true }))
        XCTAssertTrue(try db.hasEventDeferredContent())
        try db.clearBodies()
        XCTAssertFalse(try db.hasEventDeferredContent())
        XCTAssertTrue(try db.search("stablebody", options: options).isEmpty)
    }
    func testRevalidationKeepsUnchangedMetadataButHidesOfflineBodyWithSameMtime() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("fixture.txt")
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        let old = "cachedsecrettoken"
        let new = "revisedlocalbody"
        func writePreservingTimestamp(_ value: String) throws {
            try Data(value.utf8).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path)
        }
        try writePreservingTimestamp(old)
        let modified = try XCTUnwrap(file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).timeIntervalSince1970
        let row = FileIndexRecord(path: file.path, name: file.lastPathComponent, volume: "/", modified: modified,
                                  directory: false, symlink: false)
        let db = try FileSearchIndex(url: folder.appendingPathComponent("index.sqlite"))
        var options = FileSearchOptions(roots: [folder.path]); options.contentSearch = true
        try db.stageMetadata(row, root: folder.path, epoch: "c:before", contentSearch: true)
        let original = try XCTUnwrap(db.nextContentJobs(certifiedOnly: true).first)
        XCTAssertTrue(try db.applyContent([.init(job: original, result: FileContentReader.Session().readResult(original))]))
        XCTAssertEqual(try db.search(old, options: options).count, 1)

        try writePreservingTimestamp(new)
        let changed = URL(fileURLWithPath: file.path)
        XCTAssertEqual(try changed.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.timeIntervalSince1970, modified)
        let diagnostics = db.writeDiagnostics
        try db.prepareTransientSeen(epoch: "c:replay")
        try db.stageMetadata(row, root: folder.path, epoch: "c:replay", contentSearch: true, revalidateUnchangedBody: true)
        let checked = try XCTUnwrap(db.nextContentJobs(certifiedOnly: true).first)
        XCTAssertNotEqual(checked.proof, original.proof)
        XCTAssertEqual(db.writeDiagnostics.metadataWrites, diagnostics.metadataWrites)
        XCTAssertEqual(db.writeDiagnostics.seenWrites, diagnostics.seenWrites)
        XCTAssertEqual(db.writeDiagnostics.metadataSkips, diagnostics.metadataSkips + 1)
        XCTAssertTrue(try db.search(old, options: options).isEmpty)
        XCTAssertEqual(try db.search("fixture", options: options).count, 1)
        try db.stageMetadata(row, root: folder.path, epoch: "c:replay", contentSearch: true, revalidateUnchangedBody: true)
        XCTAssertEqual(try db.nextContentJob()?.token, checked.token, "Matching queued certificate need not be rewritten")
        XCTAssertTrue(try db.applyContent([.init(job: checked, result: FileContentReader.Session().readResult(checked))]))
        XCTAssertTrue(try db.search(old, options: options).isEmpty)
        XCTAssertEqual(try db.search(new, options: options).count, 1)

        // Same size and same mtime, in place: ctime must still reject reuse.
        let replacement = String(repeating: "k", count: new.utf8.count)
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data(replacement.utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path)
        try db.stageMetadata(row, root: folder.path, epoch: "c:in-place", contentSearch: true, revalidateUnchangedBody: true)
        let inPlace = try XCTUnwrap(db.nextContentJobs(certifiedOnly: true).first)
        XCTAssertNotEqual(inPlace.proof, checked.proof)
        XCTAssertTrue(try db.search(new, options: options).isEmpty)
    }

    func testRecoveryReusesOnlyCurrentlyAccessibleStoredBodyProofs() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("index.sqlite")
        var db = try FileSearchIndex(url: url)
        let records = try (0..<32).map { index -> FileIndexRecord in
            let file = folder.appendingPathComponent("fixture-\(index).txt")
            try Data((index == 0 ? "" : "reusable-body-\(index)\n").utf8).write(to: file)
            let mtime = try XCTUnwrap(file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            return .init(path: file.path, name: file.lastPathComponent, volume: "/", modified: mtime.timeIntervalSince1970,
                         directory: false, symlink: false)
        }
        for row in records { try db.stageMetadata(row, root: folder.path, epoch: "c:initial", contentSearch: true) }
        while let job = try db.nextContentJob() {
            _ = try db.applyContent([.init(job: job, result: FileContentReader.Session().readResult(job))])
            XCTAssertNotNil(try db.verifiedBodyProof(path: job.path, root: job.root))
        }
        db = try FileSearchIndex(url: url)
        try db.prepareTransientSeen(epoch: "c:replay")
        let diagnostics = db.writeDiagnostics
        for row in records {
            try db.stageMetadata(row, root: folder.path, epoch: "c:replay", contentSearch: true, revalidateUnchangedBody: true)
        }
        XCTAssertNil(try db.nextContentJob(), "A verified restart must not enqueue the same 32 bodies")
        XCTAssertEqual(db.writeDiagnostics.metadataWrites, diagnostics.metadataWrites)
        XCTAssertEqual(db.writeDiagnostics.contentWrites, diagnostics.contentWrites)
        XCTAssertEqual(db.writeDiagnostics.seenWrites, diagnostics.seenWrites)
        try db.discardTransientSeen(epoch: "c:replay")

        // An old or otherwise untrusted caller cannot reuse a saved body
        // just by presenting its certificate without a current access check.
        let row = records[0]
        let proof = try XCTUnwrap(FileContentReader.Session().certify(path: row.path, owner: folder.path, modified: row.modified, cancelled: { false }))
        try db.stagePreparedMetadata(row, root: folder.path, epoch: "c:unchecked", contentSearch: true,
                                     revalidateUnchangedBody: true, proof: proof)
        let job = try XCTUnwrap(db.nextContentJob())
        XCTAssertThrowsError(try db.completeContent(job, body: "not committed", isCancelled: { true }))
    }

    func testRecoveryDoesNotReuseProofAfterParentLosesAccess() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let parent = folder.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)
            try? FileManager.default.removeItem(at: folder)
        }
        let file = parent.appendingPathComponent("permission.txt")
        let text = "permission-sensitive text"
        try Data(text.utf8).write(to: file)
        let modified = try XCTUnwrap(file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        let row = FileIndexRecord(path: file.path, name: file.lastPathComponent, volume: "/", modified: modified.timeIntervalSince1970,
                                  directory: false, symlink: false)
        let db = try FileSearchIndex(url: folder.appendingPathComponent("index.sqlite"))
        var options = FileSearchOptions(roots: [folder.path]); options.contentSearch = true
        try db.stageMetadata(row, root: folder.path, epoch: "c:before", contentSearch: true)
        let original = try XCTUnwrap(db.nextContentJobs(certifiedOnly: true).first)
        XCTAssertTrue(try db.applyContent([.init(job: original, result: FileContentReader.Session().readResult(original))]))
        XCTAssertEqual(try db.search(text, options: options).count, 1)

        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: parent.path)
        try db.stageMetadata(row, root: folder.path, epoch: "c:denied", contentSearch: true, revalidateUnchangedBody: true)
        XCTAssertNil(try db.nextContentJobs(certifiedOnly: true).first)
        XCTAssertTrue(try db.search(text, options: options).isEmpty, "Old text must not survive access loss")

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)
        try db.stageMetadata(row, root: folder.path, epoch: "c:restored", contentSearch: true, revalidateUnchangedBody: true)
        XCTAssertNotNil(try db.nextContentJobs(certifiedOnly: true).first,
                        "Only a new verification can unblock the hidden body")
    }

    func testLegacyAndExplicitRebuildDoNotUsePreviouslyStoredBodyProof() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("legacy.txt")
        let body = "current verified text"
        try Data(body.utf8).write(to: file)
        let modified = try XCTUnwrap(file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        let row = FileIndexRecord(path: file.path, name: file.lastPathComponent, volume: "/", modified: modified.timeIntervalSince1970,
                                  directory: false, symlink: false)
        let db = try FileSearchIndex(url: folder.appendingPathComponent("index.sqlite"))
        try db.put(row, body: "legacy body without a certificate", root: folder.path, epoch: "c:legacy")
        try db.stageMetadata(row, root: folder.path, epoch: "c:replay", contentSearch: true, revalidateUnchangedBody: true)
        let legacy = try XCTUnwrap(db.nextContentJobs(certifiedOnly: true).first)
        XCTAssertTrue(try db.applyContent([.init(job: legacy, result: FileContentReader.Session().readResult(legacy))]))
        try db.stageMetadata(row, root: folder.path, epoch: "c:force", contentSearch: true, force: true, revalidateUnchangedBody: true)
        XCTAssertNotNil(try db.nextContentJobs(certifiedOnly: true).first, "Explicit rebuild still verifies the body")
        try db.clearBodies()
        try db.stageMetadata(row, root: folder.path, epoch: "c:resumed", contentSearch: true, revalidateUnchangedBody: true)
        XCTAssertNotNil(try db.nextContentJobs(certifiedOnly: true).first, "Clearing bodies also destroys reuse evidence")
    }

    func testSkippedOversizedBodyIsNotStampedAsVerified() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("oversized.txt")
        try Data().write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 2_097_153)
        try handle.close()
        let modified = try XCTUnwrap(file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        let row = FileIndexRecord(path: file.path, name: file.lastPathComponent, volume: "/", modified: modified.timeIntervalSince1970,
                                  directory: false, symlink: false)
        let db = try FileSearchIndex(url: folder.appendingPathComponent("index.sqlite"))
        try db.stageMetadata(row, root: folder.path, epoch: "c:first", contentSearch: true)
        let job = try XCTUnwrap(db.nextContentJobs(certifiedOnly: true).first)
        let result = try FileContentReader.Session().readResult(job)
        guard case .skipped = result else { return XCTFail("Oversized input must remain metadata-only") }
        _ = try db.applyContent([.init(job: job, result: result)])
        XCTAssertNil(try db.verifiedBodyProof(path: job.path, root: job.root))
        XCTAssertNil(try db.nextContentJob())
    }

    func testDeferredContentYieldScalesWithBatchCostAndVisibility() {
        XCTAssertEqual(FileContentPacing.delay(batchSeconds: 0.01, foreground: false, lowPower: false), 0.25)
        XCTAssertEqual(FileContentPacing.delay(batchSeconds: 0.4, foreground: false, lowPower: false), 1.2, accuracy: 0.0001)
        XCTAssertEqual(FileContentPacing.delay(batchSeconds: 0.4, foreground: true, lowPower: false), 0.4)
        XCTAssertEqual(FileContentPacing.delay(batchSeconds: 0.4, foreground: true, lowPower: true), 2)
        XCTAssertEqual(FileContentPacing.delay(batchSeconds: 0.01, foreground: false, lowPower: false, jobs: 32), 1)
        XCTAssertEqual(FileContentPacing.delay(batchSeconds: 0.01, foreground: false, lowPower: true, jobs: 32), 2)
    }

    func testNativeUnreadableFileClassifiesAsPermission() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("fixture.txt")
        try Data("fixture".utf8).write(to: file)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            try? FileManager.default.removeItem(at: folder)
        }
        let modified = try XCTUnwrap(file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).timeIntervalSince1970
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let db = try FileSearchIndex(url: folder.appendingPathComponent("index.sqlite"))
        try db.stageMetadata(.init(path: file.path, name: file.lastPathComponent, volume: "/", modified: modified,
                                   directory: false, symlink: false), root: folder.path, epoch: "c:test", contentSearch: true)
        let job = try XCTUnwrap(db.nextContentJobs(certifiedOnly: true).first)
        XCTAssertThrowsError(try FileContentReader.read(job)) { XCTAssertEqual(FileContentReader.classify($0), .permission) }
    }
    func testVersionTwoQueueMigrationAndFailureClassification() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("index.sqlite")
        var db: FileSearchIndex? = try FileSearchIndex(url: url)
        try db!.stageMetadata(record(), root: "/fixture", epoch: "c:legacy", contentSearch: true)
        let token = try XCTUnwrap(db!.nextContentJob()).token
        db = nil
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &raw), SQLITE_OK)
        defer { sqlite3_close(raw) }
        XCTAssertEqual(sqlite3_exec(raw, "ALTER TABLE file_content_queue DROP COLUMN attempts; ALTER TABLE file_content_queue DROP COLUMN failure; ALTER TABLE file_content_queue DROP COLUMN revision; PRAGMA user_version=2", nil, nil, nil), SQLITE_OK)
        db = try FileSearchIndex(url: url)
        XCTAssertEqual(try db!.nextContentJob()?.token, token)
        XCTAssertEqual(try db!.stats().entries, 1)
        XCTAssertEqual(FileContentReader.classify(FileContentReader.Failure.changed), .changed)
        XCTAssertEqual(FileContentReader.classify(CancellationError()), .cancelled)
        XCTAssertEqual(FileContentReader.classify(NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))), .permission)
        XCTAssertEqual(FileContentReader.classify(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))), .missing)
        XCTAssertEqual(FileContentReader.classify(NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))), .transient)
    }
}

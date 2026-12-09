import Foundation
import AppKit
import KeylaneCore
import UniformTypeIdentifiers
import CoreServices

let app = NSApplication.shared
let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["KEYLANE_FILE_TEST_ROOT"]!)
let scope = root.appendingPathComponent("scope")
try FileManager.default.createDirectory(at:scope,withIntermediateDirectories:true)
var pageBox = CGRect(x:0,y:0,width:612,height:792)
let pdf = CGContext(scope.appendingPathComponent("作业-2.pdf") as CFURL, mediaBox:&pageBox,nil)!
pdf.beginPDFPage(nil)
NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext:pdf,flipped:false)
("PDF DOCUMENT NEEDLE" as NSString).draw(at:CGPoint(x:30,y:500),withAttributes:[.font:NSFont.systemFont(ofSize:18),.foregroundColor:NSColor.black])
NSGraphicsContext.restoreGraphicsState(); pdf.endPDFPage(); pdf.closePDF()
try Data("LOCAL CONTENT NEEDLE".utf8).write(to:scope.appendingPathComponent("报告 预算2026.txt"))
let mixedContent = scope.appendingPathComponent("预算-fixture.md")
let nameOnly = scope.appendingPathComponent("预算 季度材料.txt")
let contentOnly = scope.appendingPathComponent("synopsis.txt")
try Data("季度材料 and English body".utf8).write(to: mixedContent)
try Data().write(to: nameOnly)
try Data("预算和季度材料".utf8).write(to: contentOnly)
try Data([0xff, 0xfe, 0x00] + Array("invalidbodyfixture".utf8)).write(to: scope.appendingPathComponent("invalid.txt"))
try Data("unknownformatfixture".utf8).write(to: scope.appendingPathComponent("unknown.docx"))
try Data("invalidpdffixture".utf8).write(to: scope.appendingPathComponent("invalid.pdf"))
let limitText = "boundaryheadfixture" + String(repeating: "x", count: 100_000 - "boundaryheadfixture".count) + "boundarytailfixture"
try Data(limitText.utf8).write(to: scope.appendingPathComponent("long-body.txt"))
var maxSize = Data("bytelimitfixture".utf8)
maxSize.append(Data(repeating: 0x78, count: 2_097_152 - maxSize.count))
try maxSize.write(to: scope.appendingPathComponent("max-bytes.txt"))
maxSize.append(0x78)
try maxSize.write(to: scope.appendingPathComponent("oversized.txt"))
try Data("*.log\n!keep.log\n".utf8).write(to:scope.appendingPathComponent(".gitignore"))
try Data("ignored".utf8).write(to:scope.appendingPathComponent("skip.log"))
try Data("kept".utf8).write(to:scope.appendingPathComponent("keep.log"))
try Data("hidden".utf8).write(to:scope.appendingPathComponent(".隐藏文件.txt"))
let wideDirectory = scope.appendingPathComponent("wide", isDirectory: true)
try FileManager.default.createDirectory(at: wideDirectory, withIntermediateDirectories: false)
for index in 0..<130 {
    try Data("batch fixture".utf8).write(to: wideDirectory.appendingPathComponent("batch-fixture-\(index).txt"))
}
let suite = "org.keylane.file-integration." + UUID().uuidString
let prefs = UserDefaults(suiteName:suite)!
let excluded = scope.appendingPathComponent("already-excluded", isDirectory: true)
try FileManager.default.createDirectory(at: excluded, withIntermediateDirectories: false)
let exclusion = AutomaticFileExclusion(path: excluded.path, reason: "fixture", events: 0)
let pythonCache = scope.appendingPathComponent("package/__pycache__", isDirectory: true)
try FileManager.default.createDirectory(at: pythonCache, withIntermediateDirectories: true)
let pythonBytecode = pythonCache.appendingPathComponent("python-bytecode-fixture.pyc")
try Data("compiled fixture".utf8).write(to: pythonBytecode)
let oldPythonExclusion = AutomaticFileExclusion(path: pythonCache.path, reason: "fixture", events: 7)
prefs.set(try JSONEncoder().encode([exclusion, oldPythonExclusion]), forKey: "fileSearchAutomaticExclusions")
let localScope = root.appendingPathComponent("always-available", isDirectory: true)
try FileManager.default.createDirectory(at: localScope, withIntermediateDirectories: false)
prefs.set([scope.path, localScope.path], forKey: "fileSearchSelectedScopes")
defer { prefs.removePersistentDomain(forName:suite) }
var config = FileSearchOptions(roots:[scope.path]); config.ignorePatterns = ["*.tmp"]
prefs.set(try JSONEncoder().encode(config), forKey: "fileSearchOptions")
var systemRecents: [RecentlyUsedFile] = []
var deferredRecents: (([RecentlyUsedFile]) -> Void)?
var deferRecents = false
var recentQueryScopes: [[String]] = []
let controller = FileSearchController(directory: root.appendingPathComponent("index"), preferences: prefs, defaultOptions: config,
                                      recentSpotlightSearch: { roots, completion in
    recentQueryScopes.append(roots)
    if deferRecents { deferredRecents = completion }
    else { completion(systemRecents) }
})
precondition(controller.options.ignorePatterns == ["*.tmp", "__pycache__"])
precondition(controller.automaticExclusions == [exclusion])
let savedAutomatic = try JSONDecoder().decode([AutomaticFileExclusion].self, from: prefs.data(forKey: "fileSearchAutomaticExclusions")!)
precondition(savedAutomatic == [exclusion], "Stale Python cache rows must be removed from stored settings too")
let migrationReload = FileSearchController(directory: root.appendingPathComponent("migration-index"), preferences: prefs, watchChanges: false, startImmediately: false)
precondition(migrationReload.options.ignorePatterns == ["*.tmp", "__pycache__"])
migrationReload.options.ignorePatterns.removeAll { $0 == "__pycache__" }
let removedReload = FileSearchController(directory: root.appendingPathComponent("removed-index"), preferences: prefs, watchChanges: false, startImmediately: false)
precondition(removedReload.options.ignorePatterns == ["*.tmp"], "An explicitly removed rule must not be restored on restart")
// Leave the active fixture's options in storage; all test settings use the isolated suite.
prefs.set(try JSONEncoder().encode(controller.options), forKey: "fileSearchOptions")
print("PASS Python cache migration: custom rules retained, old rows removed, no duplicate rule, explicit removal survives restart")
var results: [SpotlightFile] = []
var resultStatus = ""
var recordsRefresh = false; var emptyFrames = 0; var repeatedRefreshes = 0
controller.updated = { rows,status in results = rows; resultStatus = status; if recordsRefresh { repeatedRefreshes += 1; if rows.isEmpty { emptyFrames += 1 } } }
func wait(_ label: String, _ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(35)
    while !condition(), Date() < deadline { RunLoop.current.run(until:Date().addingTimeInterval(0.03)) }
    precondition(condition(), label + " status=" + controller.indexStatus + " results=" + results.map(\.id).description + " detail=" + resultStatus)
}
func verifyBatchPages(_ label: String) {
    let query = "batch-fixture"
    let expected = Set((0..<130).map { wideDirectory.appendingPathComponent("batch-fixture-\($0).txt").path })
    controller.search(query)
    wait(label + " first page") {
        !controller.indexing && !controller.isSearching && controller.lastPublishedQuery == query && results.count == 100
    }
    let first = results.map(\.id)
    precondition(controller.hasMoreFiles && Set(first).count == 100 && Set(first).isSubset(of: expected), label)
    controller.loadMoreFiles(for: query, displayedCount: first.count)
    wait(label + " final page") { !controller.isSearching && results.count == 130 && !controller.hasMoreFiles }
    let all = results.map(\.id)
    precondition(all.starts(with: first) && all.dropFirst(first.count).count == 30, label)
    precondition(Set(all) == expected && Set(all).count == all.count, label)
    print("PASS \(label): 100 + 30 distinct files, stable prefix and complete directory")
}

controller.search("")
precondition(!controller.indexing, "Opening an empty search should not start a full scan")
verifyBatchPages("Wide directory across index batches")
precondition(!controller.automaticExclusions.contains { $0.path == pythonCache.path }, "Python caches must not become automatic exclusion rows")
controller.search("python-bytecode-fixture")
wait("Default Python cache rule skips files") { !controller.isSearching && results.isEmpty }
verifyBatchPages("Restore batch query")
controller.options.ignorePatterns.removeAll { $0 == "__pycache__" }
controller.startIndex(force: true)
controller.search("python-bytecode-fixture")
wait("Removing Python cache rule allows indexing") { !controller.indexing && results.contains { $0.id == pythonBytecode.path } }
precondition(!controller.automaticExclusions.contains { $0.path == pythonCache.path })
print("PASS Python cache scan: skipped by default without automatic rows; editable rule removal allows indexing")
if ProcessInfo.processInfo.environment["KEYLANE_VERIFY_PYCACHE_ONLY"] == "1" {
    controller.stopRuntime()
    exit(0)
}
// Restore the fixture before unrelated file-content and disconnected-scope scenarios.
controller.options.ignorePatterns.append("__pycache__")
controller.startIndex(force: true)
verifyBatchPages("Restore batch query after editable cache rule")
let toolPageQuery = controller.lastPublishedQuery
let toolPageRows = results
var toolSearchFinished = false
Task { @MainActor in
    let files = try! await controller.aiSearch("batch-fixture", limit: 3)
    precondition(files.count == 3 && files.allSatisfy { $0.name.contains("batch-fixture") && !$0.matchesContent })
    precondition(controller.lastPublishedQuery == toolPageQuery && results == toolPageRows)
    toolSearchFinished = true
}
wait("Independent read-only AI filename query") { toolSearchFinished }
print("PASS AI filename query: bounded indexed results, no content matching, visible query and rows unchanged")
controller.search("作业")
wait("Chinese filename") { !controller.indexing && results.contains { $0.name == "作业-2.pdf" } }
precondition(results.first(where: { $0.name == "作业-2.pdf" })?.contentType?.conforms(to: .pdf) == true,
             "Published search results must carry the type used by the UI filter")
let directory = scope.appendingPathComponent("keylane-filter-folder.pdf", isDirectory: true)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
controller.search("keylane-filter-folder")
wait("Folder metadata") { results.first?.isDirectory == true }
controller.search("作业")
wait("Restore original query") { !controller.isSearching && results.first?.name == "作业-2.pdf" }
recordsRefresh = true
controller.search("作业"); controller.search("作业")
controller.startIndex(); wait("Stable index refresh") { !controller.indexing }
RunLoop.current.run(until:Date().addingTimeInterval(0.2))
precondition(emptyFrames == 0 && repeatedRefreshes == 0,"Unchanged query must not clear or republish the list")
controller.search("不存在A"); controller.search("不存在B"); controller.search("作业")
wait("Final query settles after superseded inputs") { !controller.isSearching && controller.lastPublishedQuery == "作业" }
precondition(emptyFrames == 0 && results.first?.name == "作业-2.pdf")
recordsRefresh = false
controller.options.searchFromLauncher = true
precondition(!controller.indexing,"Launcher setting must not trigger a full index rebuild")
precondition(try! JSONDecoder().decode(FileSearchOptions.self,from:prefs.data(forKey:"fileSearchOptions")!).searchFromLauncher)
controller.search("预算 报告")
wait("Multiple Chinese words") { results.count == 1 && results.first?.name == "报告 预算2026.txt" }
controller.search("skip.log")
// The controller deliberately keeps the last published rows during a new
// search. Wait for this query, not a wall-clock sample of the previous one.
wait("Ignored log query settles") { !controller.isSearching && controller.lastPublishedQuery == "skip.log" }
precondition(results.isEmpty, "An ignored log must not appear in its settled query")
controller.search("keep.log"); wait("Ignore negation") { results.first?.name == "keep.log" }
// Exercise retained readers on explicit fixtures only. Inject the resulting paths
// at the system query boundary so this test does not depend on Spotlight timing.
let fixtureDB = try FileSearchIndex(url: root.appendingPathComponent("readers/index.sqlite"))
for name in ["报告 预算2026.txt", "作业-2.pdf", "预算-fixture.md", "synopsis.txt", "invalid.txt",
             "unknown.docx", "invalid.pdf", "long-body.txt", "max-bytes.txt", "oversized.txt"] {
    let url = scope.appendingPathComponent(name)
    let modified = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
    try fixtureDB.stageMetadata(.init(path: url.path, name: name, volume: "/", modified: modified.timeIntervalSince1970,
                                      directory: false, symlink: false), root: scope.path, epoch: "c:test", contentSearch: true)
}
var fixtureTexts: [String: String] = [:]
while let job = try fixtureDB.nextContentJob() {
    let text = (try? FileContentReader.read(job)) ?? ""
    fixtureTexts[job.path] = text
    let wrote = try fixtureDB.completeContent(job, body: text)
    precondition(wrote == !text.isEmpty)
}
// Exercise the real MDQuery expression, independently of the legacy SQL search.
let expression = IncrementalBody.predicate(for: "预算 季度材料")!
precondition(expression.hasPrefix(#"(kMDItemFSName == "*预算*"cd || kMDItemTextContent == "*预算*"cd) && (kMDItemFSName == "*季度材料*"cd || "#))
precondition(expression.contains(#"kMDItemTextContent == "*季度材料*"cd"#))
precondition(MDQueryCreate(nil, expression as CFString, nil, nil) != nil)
let split = IncrementalBody.predicate(for: "alpha beta")!
precondition(split == #"(kMDItemFSName == "*alpha*"cd || kMDItemTextContent == "*alpha*"cd) && (kMDItemFSName == "*beta*"cd || kMDItemTextContent == "*beta*"cd)"#)
for invalid in ["pr", "a", "foo*", "foo?", "foo\\bar", "foo\"bar", "foo\nbar"] {
    precondition(IncrementalBody.predicate(for: invalid) == nil)
}
let candidates = (0...204).map { index in
    IncrementalBody.hit(path: scope.appendingPathComponent(String(format: "%03d.txt", index)).path) { key in
        guard key as String == kMDItemFSContentChangeDate as String else { return nil }
        return Date(timeIntervalSince1970: Double(index))
    }
}.sorted { $0.precedes($1) }
let topBodies = FileSearchMerge.top(local: [], system: candidates, acceptsLocal: { _ in true },
                                    acceptsSystem: { $0.file.name != "203.txt" })!
precondition(topBodies.count == 200 && topBodies.first?.file.name == "204.txt" && topBodies.last?.file.name == "004.txt")
precondition(!topBodies.contains { $0.file.name == "203.txt" })
print("PASS Spotlight predicates, short-word and literal guards, date ordering before filtered top 200")
controller.testSpotlight = { term, _, reply in
    let words = FileSearchRules.tokens(term)
    reply(fixtureTexts.compactMap { path, text in
        let name = (path as NSString).lastPathComponent
        return words.allSatisfy { name.localizedCaseInsensitiveContains($0) || text.localizedCaseInsensitiveContains($0) } ? path : nil
    })
}
controller.search("LOCAL CONTENT")
wait("Body query settles before opting into content search") { !controller.isSearching && controller.lastPublishedQuery == "LOCAL CONTENT" }
precondition(results.isEmpty, "A body-only query must not match before content search is enabled")
controller.options.contentSearch = true
wait("Opt-in body query") { !controller.indexing && results.first?.name == "报告 预算2026.txt" }
controller.search("PDF DOCUMENT NEEDLE"); wait("PDF text extraction") { results.first?.name == "作业-2.pdf" }
controller.search("PDF DOCUMENT NEEDLE", includeContents: false)
wait("Same query restricted to file names") { !controller.isSearching && results.isEmpty }
precondition(controller.options.contentSearch && !controller.indexing)
controller.search("PDF DOCUMENT NEEDLE")
wait("Dedicated file search can still use indexed content") { results.first?.name == "作业-2.pdf" }
controller.search("预算 季度材料")
wait("Chinese name, body and mixed matches") { !controller.isSearching && results.count == 3 }
precondition(results.first?.id == nameOnly.path)
precondition(Set(results.filter(\.matchesContent).map(\.id)) == [mixedContent.path, contentOnly.path])
controller.search("预算 季度材料", includeContents: false)
wait("No content markers when searching names") { !controller.isSearching && results.map(\.id) == [nameOnly.path] }
precondition(results.first?.matchesContent == false)
controller.search("English body")
controller.search("bytelimitfixture")
wait("Latest query supersedes earlier content search") { !controller.isSearching && results.map(\.name) == ["max-bytes.txt"] }
for query in ["boundarytailfixture", "invalidbodyfixture", "unknownformatfixture", "invalidpdffixture"] {
    controller.search(query)
    wait("Unsupported body: \(query)") { !controller.isSearching && results.isEmpty }
}
controller.search("boundaryheadfixture")
wait("Text before the character cap") { !controller.isSearching && results.first?.name == "long-body.txt" }
controller.search("oversized")
wait("Oversized files retain searchable names") { !controller.isSearching && results.first?.name == "oversized.txt" }
precondition(results.first?.matchesContent == false)
controller.search("English body")
controller.cancel()
let cancelledQuery = controller.lastPublishedQuery
RunLoop.current.run(until: Date().addingTimeInterval(0.2))
precondition(!controller.isSearching && controller.lastPublishedQuery == cancelledQuery)
controller.search("English body")
wait("Repeat a cancelled content query") { !controller.isSearching && results.first?.id == mixedContent.path }
precondition(results.first?.matchesContent == true)
controller.setIndexPaused(true)
wait("Pause updates current result without editing query") { resultStatus.contains("已暂停") }
controller.search("PDF DOCUMENT NEEDLE")
wait("Paused index still finds PDF") { !controller.isSearching && results.first?.name == "作业-2.pdf" }
precondition(resultStatus.contains("已暂停"), "Paused search must describe its coverage: " + resultStatus)
controller.search("missing-content-fixture")
wait("Paused index reports a miss") { !controller.isSearching && results.isEmpty }
precondition(resultStatus.contains("已暂停"), "Paused misses must describe their coverage: " + resultStatus)
controller.options.contentSearch = false
controller.search("PDF DOCUMENT NEEDLE")
wait("Content is disabled while index is paused") { !controller.isSearching && results.isEmpty }
controller.options.contentSearch = true
controller.setIndexPaused(false)
wait("Resuming restores system results") {
    !controller.indexing && !resultStatus.contains("已暂停") && results.first?.name == "作业-2.pdf"
}
precondition(results.first?.matchesContent == true)
print("PASS body-only and mixed hits, UTF-8 and PDF boundaries, query cancellation, and system query after pause")
controller.options.includeHidden = true
wait("Hidden index scan") { !controller.indexing }
controller.search("隐藏文件"); wait("Hidden name search") { results.first?.name == ".隐藏文件.txt" }
controller.options.useIgnoreFiles = false
wait("Ignore setting update") { !controller.indexing }
controller.search("skip.log"); wait("Ignore disabled") { results.first?.name == "skip.log" }
// A record outside the changed path remains untouched. A full sweep would remove it.
let index = try FileSearchIndex(url: root.appendingPathComponent("index/index.sqlite"))
let sentinel = scope.appendingPathComponent("sentinel-unvisited.txt").path
try index.put(.init(path: sentinel, name: "sentinel-unvisited.txt", volume: "/", modified: 0,
                    directory: false, symlink: false), root: scope.path, epoch: "fixture")
let added = scope.appendingPathComponent("实时新增文件.txt")
let renamed = scope.appendingPathComponent("实时重命名文件.txt")
try Data("event fixture".utf8).write(to: added)
controller.search("实时")
wait("FSEvents refresh") { results.contains { $0.url == added } }
precondition(try! index.search("sentinel", options: controller.options).first?.id == sentinel)
controller.setQueryResultsVisible(false)
let submissionsBeforeRename = controller.testQueryDiagnostics.submitted
try FileManager.default.moveItem(at: added, to: renamed)
wait("Covered launcher still indexes a real rename") {
    controller.testEventsIdle && (try? index.search("实时", options: controller.options).map(\.url)) == [renamed]
}
precondition(controller.testQueryDiagnostics.submitted == submissionsBeforeRename)
controller.setQueryResultsVisible(true)
wait("FSEvents rename reconciles both paths") { results.map(\.url) == [renamed] }
try FileManager.default.removeItem(at: renamed)
wait("FSEvents deletion removes stale row") { results.isEmpty }
let events = controller.automaticExclusions.first { $0.path == excluded.path }?.events ?? 0
try Data("ignored event".utf8).write(to: excluded.appendingPathComponent("ignored.txt"))
wait("FSEvents reports excluded change") {
    (controller.automaticExclusions.first { $0.path == excluded.path }?.events ?? 0) > events
}
RunLoop.current.run(until: Date().addingTimeInterval(2.5))
let untouched = try index.search("sentinel", options: controller.options)
precondition(untouched.first?.id == sentinel, "An already excluded path must not trigger a full sweep")
// Create a burst larger than the old threshold in an existing directory.
let burstCount = 320
for number in 0..<burstCount {
    try Data().write(to: wideDirectory.appendingPathComponent("live-burst-\(number % 2)-\(number).txt"))
}
wait("Large FSEvents burst is indexed incrementally") {
    guard !controller.indexing else { return false }
    // Split the query so each half is below the search result cap.
    return (0..<2).allSatisfy { shard in
        (try? index.search("live-burst-\(shard)-", options: controller.options).count) == burstCount / 2
    }
}
let indexedSentinel = try index.search("sentinel", options: controller.options)
precondition(indexedSentinel.first?.id == sentinel, "An ordinary burst must not reconcile untouched paths")

let stats = controller.stats
precondition(stats.entries > 0 && stats.files > 0 && stats.bytes > 0)
let disconnected = root.appendingPathComponent("disconnected", isDirectory: true)
try FileManager.default.moveItem(at: scope, to: disconnected)
controller.options.enabled = false
controller.options.useIgnoreFiles = true
controller.options.roots = [scope.path, localScope.path]
precondition(controller.hasAuthorizedScope, "The readable scope must allow re-enabling file search")
controller.applyPermissionEnabled(true)
precondition(controller.options.enabled && controller.options.roots == [scope.path, localScope.path],
             "Enabling must retain configured scopes on disconnected volumes")
let savedOptions = try JSONDecoder().decode(FileSearchOptions.self, from: prefs.data(forKey: "fileSearchOptions")!)
precondition(savedOptions.roots == [scope.path, localScope.path], "Disconnected scope must remain in saved options")
wait("Disconnected retention scan") { !controller.indexing }
controller.search("作业"); wait("Keep offline record") { results.first?.name == "作业-2.pdf" }
try FileManager.default.moveItem(at: disconnected, to: scope)
let reconnected = scope.appendingPathComponent("reconnected-fixture.txt")
try Data("reconnected scope".utf8).write(to: reconnected)
controller.startIndex()
controller.search("reconnected-fixture")
wait("Reconnected scope indexed without selecting it again") { !controller.indexing && results.first?.id == reconnected.path }
try FileManager.default.moveItem(at: scope, to: disconnected)
controller.options.keepRemovedVolumes = false
wait("Remove offline records") { !controller.indexing && controller.stats.entries == 0 }
precondition(controller.options.roots == [scope.path, localScope.path], "Removing offline records must keep configured scopes")
var blockedOptions = config; blockedOptions.enforceDiskSpace = true
let blockedPreferences = UserDefaults(suiteName:suite+".blocked")!
blockedPreferences.set([scope.path], forKey: "fileSearchSelectedScopes")
let blocked = FileSearchController(directory:root.appendingPathComponent("blocked-index"),preferences:blockedPreferences,defaultOptions:blockedOptions,watchChanges:false,availableCapacity:{ _ in 0 })
// Restore a live synthetic scope so the low-space branch is reached.
try FileManager.default.createDirectory(at:scope,withIntermediateDirectories:true)
try Data("capacity check".utf8).write(to:scope.appendingPathComponent("capacity.txt"))
var blockedStatus = ""
blocked.updated = { _, status in blockedStatus = status }
blocked.search("capacity check")
blocked.startIndex(); wait("Low capacity blocks writes") { !blocked.indexing && blocked.indexStatus.contains("空间不足") }
wait("Search reports the low-space index failure") { blockedStatus.contains("空间不足") }
precondition(blocked.stats.entries == 0)
UserDefaults(suiteName:suite+".blocked")!.removePersistentDomain(forName:suite+".blocked")
controller.options.keepRemovedVolumes = true
wait("Reopened file scope") { !controller.indexing }
controller.search("capacity")
wait("Existing file before runtime stop") { results.first?.name == "capacity.txt" }
controller.options.includeHidden = false
controller.options.useIgnoreFiles = true
wait("Restore ignore rules before browsing") { !controller.indexing }
let browse = scope.appendingPathComponent("目录 [测试]", isDirectory: true)
try FileManager.default.createDirectory(at: browse, withIntermediateDirectories: false)
let special = browse.appendingPathComponent("A [预算]*?.txt")
let newer = browse.appendingPathComponent("Z 文件.txt")
try Data("exact file".utf8).write(to: special)
try Data("newer file".utf8).write(to: newer)
try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 15_000),
                                       .modificationDate: Date(timeIntervalSince1970: 5_000)], ofItemAtPath: special.path)
try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 3_000),
                                       .modificationDate: Date(timeIntervalSince1970: 10_000)], ofItemAtPath: newer.path)
try Data("skip-*.txt\n".utf8).write(to: browse.appendingPathComponent(".rayignore"))
try Data().write(to: browse.appendingPathComponent("skip-private.txt"))
let outside = root.appendingPathComponent("outside.txt")
try Data().write(to: outside)
let alias = browse.appendingPathComponent("outside-link")
try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: outside)
controller.search(browse.path)
wait("Browse only authorized, nonexcluded children") { !controller.isSearching && results.map(\.id) == [special.path, newer.path] }
controller.setDirectorySort(.created)
wait("Browse creation sort") { !controller.isSearching && results.map(\.id) == [special.path, newer.path] }
controller.setDirectorySort(.modified)
wait("Browse modification sort") { !controller.isSearching && results.map(\.id) == [newer.path, special.path] }
let restoredPrefs = FileSearchController(directory: root.appendingPathComponent("unused-index"), preferences: prefs, startImmediately: false)
precondition(restoredPrefs.directorySort == .modified)
let capped = root.appendingPathComponent("capped", isDirectory: true)
try FileManager.default.createDirectory(at: capped, withIntermediateDirectories: false)
try Data("skip-*.txt\n".utf8).write(to: capped.appendingPathComponent(".rayignore"))
try Data().write(to: capped.appendingPathComponent("skip-private.txt"))
try FileManager.default.createSymbolicLink(at: capped.appendingPathComponent("0-outside.txt"), withDestinationURL: outside)
let expected = try (0..<206).map { index -> URL in
    let url = capped.appendingPathComponent(String(format: "z-%03d.txt", index))
    try Data().write(to: url)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(20_000 + index))],
                                          ofItemAtPath: url.path)
    return url
}
var cappedOptions = FileSearchOptions(roots: [capped.path, scope.path])
cappedOptions.ignorePatterns = ["*.tmp"]
cappedOptions.excludedPaths = [expected[0].path, expected[205].path]
var location = FileSearchLocation(options: cappedOptions, automaticExclusions: [])
let allowed = Array(expected.dropFirst().dropLast())
let byName = try location.children(of: capped, sortedBy: .name)
let byModified = try location.children(of: capped, sortedBy: .modified)
precondition(byName.map(\.id) == allowed.prefix(200).map(\.path))
precondition(byModified.map(\.id) == allowed.reversed().prefix(200).map(\.path))
precondition((byName + byModified).allSatisfy { $0.contentType?.conforms(to: .plainText) == true })
var cancellationChecks = 0
let cancelledBrowse = try location.children(of: capped, sortedBy: .name) {
    cancellationChecks += 1
    return cancellationChecks > 12
}
precondition(cancelledBrowse.isEmpty && cancellationChecks == 13)
controller.search(special.path, standalone: false)
wait("Exact special-character path") { !controller.isSearching && results.map(\.id) == [special.path] }
controller.search(browse.path, showPathItself: true)
wait("Directory itself can be selected for detail") { !controller.isSearching && results.map(\.id) == [browse.path] }
controller.search(alias.path)
wait("Escaping symlink must not expose its target") { !controller.isSearching && results.isEmpty }
controller.search(outside.path)
wait("Outside scope") { !controller.isSearching && results.isEmpty }
controller.options.roots.append(root.path)
wait("Unapproved configured root stays unavailable") { !controller.indexing && !controller.isSearching && results.isEmpty }
controller.options.roots.removeAll { $0 == root.path }
controller.search(browse.appendingPathComponent("missing.txt").path)
wait("Missing path") { !controller.isSearching && results.isEmpty }

controller.rememberOpenedFile(try controller.inspect(special))
controller.rememberOpenedFile(try controller.inspect(newer))
controller.rememberOpenedFile(try controller.inspect(special))
controller.search("")
wait("Recents are deduplicated and ordered by successful opens") { !controller.isSearching && results.map(\.id) == [special.path, newer.path] }
precondition(prefs.stringArray(forKey: "fileSearchRecentPaths") == [special.path, newer.path])
let excludedPath = try controller.exclude(special)
wait("Exact exclusion removes recent file") { !controller.isSearching && results.map(\.id) == [newer.path] }
let storedExclusions = try JSONDecoder().decode(FileSearchOptions.self, from: prefs.data(forKey: "fileSearchOptions")!).excludedPaths
precondition(storedExclusions == [special.path])
controller.undoExclusion(excludedPath)
controller.undoExclusion(excludedPath)
wait("Undo restores the recent file") { !controller.isSearching && results.map(\.id) == [special.path, newer.path] }
let usedElsewhere = browse.appendingPathComponent("external-use-fixture.txt")
let hiddenRecent = browse.appendingPathComponent(".hidden-recent.txt")
try Data().write(to: usedElsewhere)
try Data().write(to: hiddenRecent)
let systemDate = Date().addingTimeInterval(10)
systemRecents = [
    RecentlyUsedFile(path: special.path, date: systemDate.addingTimeInterval(-100)),
    RecentlyUsedFile(path: usedElsewhere.path, date: systemDate),
    RecentlyUsedFile(path: outside.path, date: systemDate),
    RecentlyUsedFile(path: alias.path, date: systemDate),
    RecentlyUsedFile(path: hiddenRecent.path, date: systemDate),
    RecentlyUsedFile(path: browse.appendingPathComponent("skip-private.txt").path, date: systemDate),
    RecentlyUsedFile(path: browse.path, date: systemDate),
    RecentlyUsedFile(path: mixedContent.path, date: systemDate)
]
controller.search("  ")
wait("System recents merge in time order and respect file, scope and ignore rules") {
    !controller.isSearching && results.map(\.id) == [usedElsewhere.path, special.path, newer.path]
}
precondition(resultStatus == "最近使用" && recentQueryScopes.last == [scope.path, localScope.path])
precondition(prefs.stringArray(forKey: "fileSearchRecentPaths") == [special.path, newer.path],
             "System recents should not be copied into saved local history")
let expectedRecents = results.map(\.id)
var preparedSwipeIDs: [String]?
Task { preparedSwipeIDs = await controller.recentForLauncherSwipe().map(\.id) }
wait("Swipe preparation uses the same recent ordering") { preparedSwipeIDs == expectedRecents }
let afterPreparation = recentQueryScopes.count
controller.usePreparedRecentsOnNextSearch()
controller.search(" ")
wait("Swipe activation immediately reuses prepared recents") {
    !controller.isSearching && results.map(\.id) == expectedRecents
}
precondition(recentQueryScopes.count == afterPreparation, "Swipe activation started another Spotlight query")
controller.cancel()
results = []
controller.search("  ")
wait("Reopening the page republishes recents even when unchanged") {
    !controller.isSearching && results.map(\.id) == [usedElsewhere.path, special.path, newer.path]
}
let beforeRoot = recentQueryScopes.count
controller.search("", standalone: false)
wait("Empty root search does not show recents") { !controller.isSearching && results.isEmpty }
precondition(recentQueryScopes.count == beforeRoot)
deferRecents = true
controller.search("")
let finishOldRecents = deferredRecents!
controller.search("external-use-fixture")
finishOldRecents(systemRecents)
wait("A late recent result cannot replace a typed query") {
    !controller.isSearching && results.contains { $0.id == usedElsewhere.path } && resultStatus != "最近使用"
}
deferRecents = false
deferredRecents = nil
systemRecents = []
controller.startIndex(force: true)
controller.search("预算")
wait("Rebuild indexes newly created files") { !controller.indexing && results.contains { $0.id == special.path } }
controller.setIndexPaused(true)
let whilePaused = browse.appendingPathComponent("new-while-paused.txt")
try Data().write(to: whilePaused)
controller.search("预算")
wait("Paused reader still has existing results") { !controller.isSearching && results.contains { $0.id == special.path } }
controller.search("new-while-paused")
wait("Pause prevents background ingestion") { !controller.isSearching && results.isEmpty }
controller.setIndexPaused(false)
wait("Resume indexes new content and refreshes active query") { !controller.indexing && results.map(\.id) == [whilePaused.path] }

let copy = try FileResultOperations.duplicate(controller.mutationTarget(special))
let secondCopy = try FileResultOperations.duplicate(controller.mutationTarget(special))
let sourceBytes = try Data(contentsOf: special)
let copyBytes = try Data(contentsOf: copy)
precondition(copy != secondCopy && copyBytes == sourceBytes)
try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: copy.path)
do {
    _ = try controller.inspect(copy)
    preconditionFailure("Unreadable files must not be used")
} catch {}
try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy.path)
let oldTarget = try controller.mutationTarget(copy)
try FileManager.default.moveItem(at: copy, to: browse.appendingPathComponent("original-copy.txt"))
try Data().write(to: copy)
do {
    _ = try FileResultOperations.duplicate(oldTarget)
    preconditionFailure("A replacement file must not be copied with an old target")
} catch {}
if ProcessInfo.processInfo.environment["KEYLANE_VERIFY_FILE_TRASH"] == "1" {
    let unique = browse.appendingPathComponent("Keylane-Trash-Fixture-" + UUID().uuidString + ".txt")
    try FileManager.default.copyItem(at: secondCopy, to: unique)
    controller.startIndex()
    controller.search(unique.lastPathComponent)
    wait("Synthetic copy indexed before trash") { !controller.indexing && results.first?.id == unique.path }
    let target = try controller.mutationTarget(unique)
    // Constructing a confirmation target has no filesystem side effect when cancelled.
    precondition(FileManager.default.fileExists(atPath: unique.path))
    let trashed = try FileResultOperations.trash(target)!
    controller.refreshAfterFileAction(unique, removed: true)
    wait("Trashed file removed from active results") { !controller.isSearching && results.isEmpty }
    precondition(!FileManager.default.fileExists(atPath: unique.path))
    precondition(FileManager.default.fileExists(atPath: trashed.path) && FileManager.default.fileExists(atPath: special.path))
    try FileManager.default.moveItem(at: trashed, to: unique)
    precondition(FileManager.default.fileExists(atPath: unique.path))
    print("PASS synthetic copy moved to Trash and restored")
}
print("PASS authorized paths, folder sort persistence, recents, undo, pause/resume, duplicate and permission failures")
controller.stopRuntime()
precondition(!controller.isRunning && !controller.indexing && results.isEmpty && controller.options.enabled)
let resumed = scope.appendingPathComponent("runtime-restored.txt")
try Data("file created while disabled".utf8).write(to: resumed)
RunLoop.current.run(until: Date().addingTimeInterval(1))
precondition(results.isEmpty && !controller.indexing && controller.options.roots.contains(scope.path))
controller.startRuntime()
controller.startIndex()
controller.search("runtime-restored")
wait("File changed while disabled appears after restart") { !controller.indexing && results.first?.id == resumed.path }
let drag = try controller.prepareFileDrag(resumed)
precondition(drag.urls == [resumed])
controller.removeScope(scope.path)
do {
    _ = try controller.prepareFileDrag(resumed)
    preconditionFailure("Removed authorization must reject new drags even for a previously indexed row")
} catch {}
precondition(drag.urls == [resumed] && FileManager.default.fileExists(atPath: resumed.path),
             "Removing a scope must not mutate a prepared source file")
print("PASS removed scope rejects new file drags; prepared source remains unchanged (not OS authorization revocation)")
controller.stopRuntime()
do {
    _ = try controller.prepareFileDrag(resumed)
    preconditionFailure("Stopped file search must reject new drags")
} catch {}
blocked.stopRuntime()
print("PASS file controller: stable refresh/no empty frames, stale-query cancellation, launcher preference, Chinese filename, multiple keywords, ignore/negation, opt-in text/PDF content, low-space pause, hidden files, ignore toggle, FSEvents refresh, real stats, offline retention/removal")

// Production defaults: use the system body query only inside an authorized scope.
do {
    let settings = UserDefaults(suiteName: suite + ".spotlight")!
    defer { settings.removePersistentDomain(forName: suite + ".spotlight") }
    let scope = root.appendingPathComponent("spotlight-fixture")
    try FileManager.default.createDirectory(at: scope, withIntermediateDirectories: true)
    let folder = scope.appendingPathComponent("offline.noindex")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let offline = folder.appendingPathComponent("offline-item.txt")
    try Data("offlinebodyfixture".utf8).write(to: offline)
    let file = scope.appendingPathComponent("spotlight-name.txt")
    try Data("syntheticbody".utf8).write(to: file)
    var defaults = FileSearchController.defaults
    precondition(defaults.contentSearch && !defaults.enabled)
    defaults.enabled = true
    defaults.roots = [scope.path]
    defaults.ignorePatterns = []
    settings.set(defaults.roots, forKey: "fileSearchSelectedScopes")
    let store = root.appendingPathComponent("spotlight-store")
    let search = FileSearchController(directory: store, preferences: settings, defaultOptions: defaults, watchChanges: false)
    defer { search.stopRuntime() }
    var ids = [String]()
    search.updated = { rows,_ in ids = rows.map(\.id) }
    for standalone in [true, false] {
        search.search("spotlight-name", standalone: standalone)
        wait("Filename in Spotlight mode") { !search.indexing && !search.isSearching && ids == [file.path] }
        search.cancel()
    }
    let database = try FileSearchIndex(url: store.appendingPathComponent("index.sqlite"))
    let job = try database.nextContentJob()
    let proof = try database.verifiedBodyProof(path: file.path, root: scope.path)
    precondition(job == nil && proof == nil)
    search.testSpotlight = { _, _, reply in reply([]) }
    search.search("offline-item")
    wait("Excluded system folder retains filenames") { !search.isSearching && ids == [offline.path] }
    search.search("offlinebodyfixture")
    wait("No automatic local fallback") { !search.isSearching && ids.isEmpty }
    precondition(try! database.verifiedBodyProof(path: offline.path, root: scope.path) == nil)
    precondition(try! database.nextContentJob() == nil)
    search.options.contentSearch = false
    let restored = try JSONDecoder().decode(FileSearchOptions.self, from: settings.data(forKey: "fileSearchOptions")!)
    precondition(!restored.contentSearch)
    print("PASS Spotlight defaults, both filename routes, no regular local body, explicit opt-out")
}

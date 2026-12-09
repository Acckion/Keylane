import Foundation
import KeylaneCore

// Opt-in real Spotlight test. Point KEYLANE_SPOTLIGHT_TEST_PARENT at a writable,
// indexed directory, then run this file with scripts/verify-files.sh.
guard let parent = ProcessInfo.processInfo.environment["KEYLANE_SPOTLIGHT_TEST_PARENT"] else {
    fatalError("Set KEYLANE_SPOTLIGHT_TEST_PARENT to an indexed test directory")
}
let scope = URL(fileURLWithPath: parent).appendingPathComponent("KLPageTest-" + UUID().uuidString)
try FileManager.default.createDirectory(at: scope, withIntermediateDirectories: false)
defer { try? FileManager.default.removeItem(at: scope) }
let term = "klpage" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
for i in 0..<235 {
    let file = scope.appendingPathComponent("item-\(i).txt")
    try Data(term.utf8).write(to: file)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(1700000000 + i))], ofItemAtPath: file.path)
}
let importer = Process()
importer.executableURL = URL(fileURLWithPath: "/usr/bin/mdimport")
importer.arguments = ["-i", scope.path]
try importer.run()
importer.waitUntilExit()
precondition(importer.terminationStatus == 0)
let body = IncrementalBody()
let deadline = Date().addingTimeInterval(60)
while Date() < deadline {
    body.stop()
    body.request(term, roots: [scope.path], local: [], limit: 100) {}
    while !body.done && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    if body.done && body.candidateCount == 235 { break }
    RunLoop.current.run(until: Date().addingTimeInterval(1))
}
precondition(body.done && body.candidateCount == 235, "Spotlight did not gather the full synthetic scope")
let ordered = (0..<235).reversed().map { "item-\($0).txt" }
precondition(body.hasNextBatch && body.inspectedCount == 100)
precondition(body.rows.map(\.file.name) == Array(ordered.prefix(100)))
let retained = body.rows.prefix(80)
body.readNextBatch(keeping: Set(retained.map(\.file.id)))
precondition(body.hasNextBatch && body.inspectedCount == 200)
precondition(body.rows.map(\.file.name) == Array(ordered.prefix(80)) + Array(ordered[100..<200]))
body.readNextBatch()
precondition(!body.hasNextBatch && body.inspectedCount == 235)
precondition(body.rows.map(\.file.name) == Array(ordered.prefix(80)) + Array(ordered[100...]))
body.stop()
body.readNextBatch()
precondition(body.rows.isEmpty && !body.hasNextBatch)
print("PASS native date order, bounded extraction, filtered refill, tail and cancellation")

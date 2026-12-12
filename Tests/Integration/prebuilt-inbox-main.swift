import Foundation
import KeylaneCore

@main
enum InboxFixture {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let base = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: base) }
        let inbox = base.appendingPathComponent("inbox")
        let controller = PrebuiltExtensionInbox(inbox: inbox, config: base)
        func fixture(_ path: String, _ name: String) throws -> URL {
            let url = base.appendingPathComponent(path)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            let manifest = #"{"author":"sample","name":"\#(name)","title":"\#(name)","commands":[{"name":"run","title":"Run","mode":"no-view"}]}"#
            try Data(manifest.utf8).write(to: url.appendingPathComponent("package.json"))
            try Data("module.exports = () => 42".utf8).write(to: url.appendingPathComponent("run.js"))
            return url
        }
        func waitUntilIdle(_ controller: PrebuiltExtensionInbox) async throws {
            for _ in 0..<500 {
                if !controller.busy { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            fatalError("Import did not finish")
        }
        let folder = try fixture("local", "local")
        _ = try fixture("raycast/extensions/a", "alpha")
        _ = try fixture("raycast-x/extensions/a", "alpha")
        _ = try fixture("raycast-x/extensions/b", "beta")
        controller.start(.discover)
        controller.start(.folder(folder))
        try await waitUntilIdle(controller)
        precondition(controller.choices.map(\.name) == ["alpha", "beta"])
        controller.choices = [] // Dismiss the picker.
        let contents = try fm.contentsOfDirectory(atPath: inbox.path)
        precondition(contents.isEmpty && controller.packages.isEmpty)
        controller.start(.discover)
        try await waitUntilIdle(controller)
        controller.start(.selected([controller.choices[0]]))
        try await waitUntilIdle(controller)
        precondition(controller.packages.map(\.name) == ["alpha"])
        controller.start(.folder(folder))
        try await waitUntilIdle(controller)
        precondition(controller.packages.map(\.name) == ["alpha", "local"])
        controller.start(.folder(folder))
        try await waitUntilIdle(controller)
        precondition(controller.status?.contains("不会被覆盖") == true)
        controller.start(.discover)
        try await waitUntilIdle(controller)
        precondition(controller.choices.map(\.name) == ["beta"])
        let next = PrebuiltExtensionInbox(inbox: inbox, config: base)
        next.start(.reload)
        try await waitUntilIdle(next)
        precondition(next.packages.map(\.name) == ["alpha", "local"] && next.choices.isEmpty)
        for package in next.packages {
            let plan = try RaycastPrebuiltImport.buildPlan(inbox.appendingPathComponent(package.name))
            precondition(plan.entries == ["src/run.js"])
        }
        print("PASS discovery, busy rejection, cancellation, selected subset, folder, conflict, rescan, reopen")
    }
}

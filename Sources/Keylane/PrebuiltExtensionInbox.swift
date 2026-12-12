#if KEYLANE_LOCAL_STORE_TEST
import Foundation
import KeylaneCore
import Combine

@MainActor
final class PrebuiltExtensionInbox: ObservableObject {
    typealias Item = RaycastPrebuiltImport.Item
    enum Operation: Sendable {
        case reload, discover, folder(URL), selected(Set<Item>)
    }

    @Published private(set) var packages: [Item] = []
    @Published private(set) var busy = false
    @Published private(set) var status: String?
    @Published var choices: [Item] = []
    let inbox: URL
    private let config: URL

    init(inbox: URL, config: URL) {
        self.inbox = inbox
        self.config = config
    }

    func start(_ operation: Operation) {
        guard !busy else { return }
        busy = true
        choices = []
        status = nil
        Task {
            defer { busy = false }
            do {
                let (inventory, candidates, message) = try await Task.detached(priority: .userInitiated) { [inbox, config] in
                    try Self.perform(operation, inbox: inbox, config: config)
                }.value
                packages = inventory
                choices = candidates
                status = message
            } catch {
                // A batch may have committed some packages before an output error.
                packages = await Task.detached(priority: .utility) { [inbox] in
                    (try? RaycastPrebuiltImport.inventory(inbox: inbox)) ?? []
                }.value
                status = "无法完成操作。请检查目录权限、清单和已构建的命令文件，已有同名包不会被覆盖。"
            }
        }
    }

    nonisolated static func perform(_ operation: Operation, inbox: URL, config: URL) throws -> ([Item], [Item], String?) {
        let fm = FileManager.default
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var candidates: [Item] = []
        var message: String?
        switch operation {
        case .reload: break
        case .discover:
            candidates = try RaycastPrebuiltImport.discover(config: config, inbox: inbox)
            if candidates.isEmpty { message = "没有找到可新增的 Raycast 扩展。" }
        case .folder(let url):
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let item = try RaycastPrebuiltImport.folder(url, into: inbox)
            message = "已导入 \(item.title)，共 \(item.commands.count) 个命令。"
        case .selected(let selected):
            let added = try RaycastPrebuiltImport.raycast(config: config, into: inbox, selected: selected)
            message = "已导入 \(added.count) 个扩展。"
            let skipped = selected.count - added.count
            if skipped > 0 { message = "已导入 \(added.count) 个，跳过 \(skipped) 个已存在、已变化或不符合要求的扩展。" }
        }
        return (try RaycastPrebuiltImport.inventory(inbox: inbox), candidates, message)
    }
}
#endif

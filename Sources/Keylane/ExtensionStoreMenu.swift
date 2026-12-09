import KeylaneCore
import SwiftUI

/// The controller supplies live, receipt-checked operations. Grouping never executes them.
enum ExtensionStoreMenu {
    static func directoryOperations(_ operations: [LauncherAction], installed: Bool, artwork: NSImage?) -> [LauncherAction] {
        let shortcut = KeyboardShortcut(.return, modifiers: .command)
        if let install = operations.first(where: { $0.id == "store-install" }) {
            var action = install
            action.shortcut = shortcut
            return [action]
        }
        if !installed && operations.isEmpty {
            return [.init(id: "store-install", title: "安装扩展", icon: "arrow.down.circle",
                          shortcut: shortcut, enabled: false)]
        }
        let commands = operations.filter { $0.id.hasPrefix("store-run-") }
        guard !commands.isEmpty else { return operations }
        let open = LauncherAction(id: "store-commands", title: "打开命令…", icon: "storefront",
                                  shortcut: shortcut, artwork: artwork,
                                  submenu: .init(title: "命令", items: commands))
        return [open] + operations.filter { !$0.id.hasPrefix("store-run-") }
    }

    static func webActions(source: RaycastStoreSource?, storeURL: URL?) -> [LauncherAction] {
        let links = source.map { StoreLinks(source: $0, storeURL: storeURL) }
        func link(_ id: String, _ title: String, _ icon: String, _ shortcut: KeyboardShortcut?,
                  _ url: URL?, group: Int = 1) -> LauncherAction {
            .init(id: id, title: title, icon: icon, shortcut: shortcut, group: group, enabled: url != nil) {
                if let url { NSWorkspace.shared.open(url) }
            }
        }
        return [
            link("source", "在浏览器中打开", "globe", .init("o", modifiers: .command), storeURL),
            .init(id: "copy-url", title: "复制扩展链接", icon: "clipboard", shortcut: .init("c", modifiers: [.option, .command]),
                  group: 1, enabled: storeURL != nil) {
                guard let storeURL else { return }
                _ = ExtensionClipboardContent(text: storeURL.absoluteString).write(to: .general)
            },
            link("developer", "查看开发者", "person", .init("o", modifiers: [.option, .shift, .command]), storeURL?.deletingLastPathComponent()),
            link("readme", "查看 README", "info.circle", .init("r", modifiers: [.option, .shift, .command]), links?.readme),
            link("code", "查看源代码", "chevron.left.forwardslash.chevron.right", .init("o", modifiers: [.shift, .command]), links?.code),
            link("fork", "Fork 扩展", "arrow.triangle.branch", nil, links?.fork),
            link("bug", "报告问题", "ladybug", .init("b", modifiers: [.option, .command]), links?.issue(feature: false), group: 2),
            link("feature", "请求新功能", "lightbulb", .init("f", modifiers: [.option, .command]), links?.issue(feature: true), group: 2)
        ]
    }
}

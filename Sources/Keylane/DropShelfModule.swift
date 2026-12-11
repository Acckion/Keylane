import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import KeylaneCore

enum DropShelfModule {
    static let folderObservationID = "keylane.drop-shelf.folders"
    static let screenshotFolder = SettingsItem(id: "dropShelf.folders.screenshots", page: folderObservationID,
                                                title: "截图文件夹", keywords: "截屏 录屏 文件夹观察 截图目录 暂存架 分组 超时")
    static let downloadFolder = SettingsItem(id: "dropShelf.folders.downloads", page: folderObservationID,
                                              title: "下载文件夹", keywords: "下载目录 文件夹观察 暂存架 分组 超时")

    static func make(model: Model) -> LauncherModule {
        let controller = model.dropShelf
        let settingsID = "keylane.drop-shelf"
        let definitions: [(String, String, String, () -> Void)] = [
            ("drop-shelf-new", "新建暂存架", "tray.badge", { controller.create() }),
            ("drop-shelf-clipboard", "从剪贴板创建暂存架", "doc.on.clipboard", controller.clipboardShelf),
            ("drop-shelf-select", "选择暂存架", "tray.full", controller.selectShelf)
        ]
        var commands: [LauncherModule.Command] = definitions.map { id, title, symbol, execute in
            .init(declaration: .init(id: .init(rawValue: id), title: title, detail: "本地暂存与跨应用拖放", symbol: symbol,
                                     keywords: ["Shelf", "Dropover", "暂存", "拖放"], destination: .action, settingsPage: settingsID),
                  execute: { _ in (NSApp.delegate as? Delegate)?.hideLauncher(); execute() })
        }
        let pageID = PageID(rawValue: "DropShelfHistory")
        let historyID = CommandID(rawValue: "drop-shelf-history")
        commands.append(.init(declaration: .init(id: historyID, title: "暂存架", detail: "搜索和管理最近与固定的暂存架", symbol: "tray.full",
                                                 keywords: ["Dropover", "Shelf History", "暂存架历史", "暂存架管理"], destination: .page(pageID), settingsPage: settingsID)))
        var page = LauncherPage(
            id: pageID, placeholder: "搜索暂存架与内容…", badge: ("暂存架", "tray.full"), actionTitle: "暂存架操作",
            contentPlacement: .underChrome,
            content: { [weak model] in AnyView(DropShelfHistoryView(controller: controller, query: model?.query ?? "")) },
            queryChanged: controller.searchShelves,
            leave: controller.endManagement,
            move: { [weak model] delta in
                controller.searchShelves(model?.query ?? ""); controller.moveShelf(delta, vertical: true)
            },
            actionContextTitle: { controller.selectedShelf?.title },
            updates: Publishers.Merge3(
                ViewObservation.changes(controller.$managedShelves),
                ViewObservation.changes(controller.$selectedShelfID),
                ViewObservation.changes(controller.$displayedShelfIDs)
            ).eraseToAnyPublisher(),
            enter: { query in controller.beginManagement(query); return nil },
            resume: { [weak model] in controller.beginManagement(model?.query ?? "") },
            typeFilterWidth: 138,
            typeFilter: { [weak model] open in
                AnyView(ResultTypeFilter(selection: Binding(get: { controller.shelfFilter }, set: { controller.shelfFilter = $0 }),
                                         options: [.init(id: "all", title: "全部暂存架", symbol: "tray.full"),
                                                   .init(id: "pinned", title: "已固定", symbol: "pin"),
                                                   .init(id: "recent", title: "未在桌面显示", symbol: "clock")],
                                         open: open, navigation: model?.navigation ?? "arrows"))
            },
            actionShortcutsEnabled: true,
            actionSnapshot: { [weak model] in
                var actions: [LauncherAction] = []
                if let shelf = controller.selectedShelf {
                    let onDesktop = controller.isShelfOpen(shelf.id)
                    actions += [
                        .init(id: "shelf-open", title: "打开浮动暂存架", icon: "arrow.up.forward.app", perform: controller.openSelectedShelf),
                        .init(id: "shelf-pin", title: onDesktop ? "取消固定" : "固定暂存架", icon: onDesktop ? "pin.slash" : "pin", perform: controller.toggleSelectedPin),
                        .init(id: "shelf-rename", title: "重命名…", icon: "pencil", perform: { controller.pendingRename = shelf }),
                        .init(id: "shelf-remove", title: "移除暂存架…", icon: "trash", group: 2, destructive: true, perform: { controller.pendingRemoval = shelf })
                    ]
                }
                actions += [
                    .init(id: "shelf-new", title: "新建暂存架", icon: "plus", group: 1, perform: { model?.runCommand(.init(rawValue: "drop-shelf-new"), origin: .menu) }),
                    .init(id: "shelf-clipboard", title: "从剪贴板创建", icon: "doc.on.clipboard", group: 1, perform: { model?.runCommand(.init(rawValue: "drop-shelf-clipboard"), origin: .menu) })
                ]
                let primary = LauncherAction(id: "shelf-primary", title: "打开浮动暂存架", icon: "arrow.up.forward.app",
                                             enabled: controller.selectedShelf != nil) { [weak model] in
                    controller.searchShelves(model?.query ?? ""); controller.openSelectedShelf()
                }
                return .init(primary: primary, items: actions, showsEmptyMenu: true)
            }
        )
        page.moveHorizontal = { controller.moveShelf($0) }
        page.navigateWhileTyping = true
        let anchor = SettingsItem(id: "dropShelf.behavior", page: settingsID, title: "暂存架交互", keywords: "晃动 摇晃 灵敏度 按键 快捷键 刘海 默认位置 添加文件 忽略应用 复制 拖出 最近 固定")
        return .init(id: .init(rawValue: settingsID), title: "暂存架", symbol: "tray", commands: commands, pages: [page],
                     settings: [.init(id: settingsID, title: "暂存架", symbol: "tray", subtitle: "收集文件、图片、链接与文字，再拖到目标应用。", order: 85,
                                      items: [anchor], content: { [weak model] in
            guard let model else { return AnyView(EmptyView()) }
            return AnyView(DropShelfPreferences(controller: controller, model: model, commands: commands, anchor: anchor))
        }), .init(id: folderObservationID, title: "文件夹观察", symbol: "folder.badge.plus",
                  subtitle: "", order: 85, items: [screenshotFolder, downloadFolder], parentID: settingsID, content: { [weak model] in
            guard let model else { return AnyView(EmptyView()) }
            return AnyView(DropShelfFolderPreferences(screenshots: model.screenshots, downloads: model.downloads, shelves: controller))
        })], services: [.init(start: { [weak model] in if let model {
            controller.openManager = { [weak model] in model?.runCommand(historyID, origin: .menu) }
            controller.start(registry: model.menuBar)
        } }, stop: controller.stop)],
        launcherShown: controller.launcherShown, launcherHidden: controller.launcherHidden)
    }
}

private struct DropShelfPreferences: View {
    @ObservedObject var controller: DropShelfController
    @ObservedObject var model: Model
    let commands: [LauncherModule.Command]
    let anchor: SettingsItem
    @State private var editingShortcuts = false
    @State private var editingIgnoredApps = false
    var body: some View {
        SettingsPageSections {
            SettingsCard {
                Button { model.openSettings(page: DropShelfModule.folderObservationID) } label: {
                    SettingsRow("文件夹观察", detail: "设置截图和下载的文件夹位置及分组超时。") {
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            SettingsCard(anchor: anchor) {
                SettingsRowWithSuboptions {
                    activationRow("晃动激活", symbol: "cursorarrow.motionlines", detail: "拖动时晃动光标。") {
                        SettingsInlineSwitch(title: "晃动激活", isOn: $controller.shakeEnabled)
                    }
                } suboptions: {
                    Picker("晃动灵敏度", selection: $controller.shakeSensitivity) {
                        ForEach(ShelfShakeSensitivity.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.disabled(!controller.shakeEnabled)
                }
                Divider()
                SettingsRowWithSuboptions {
                    activationRow("按键激活", symbol: "shift", detail: "拖动时按住所选按键。") {
                        SettingsInlineSwitch(title: "按键激活", isOn: $controller.keyActivation)
                    }
                } suboptions: {
                    Picker("激活按键", selection: $controller.activationKey) {
                        ForEach(ShelfActivationKey.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.disabled(!controller.keyActivation)
                }
            }
            SettingsCard {
                activationRow("键盘快捷键", symbol: "keyboard") {
                    Button(editingShortcuts ? "完成" : "编辑…") { editingShortcuts.toggle() }
                }
                if editingShortcuts { ExtensionCommandPreferences(model: model, commands: commands) }
            }
            SettingsCard {
                SettingsRowWithSuboptions {
                    activationRow("拖放到刘海", symbol: "tray", detail: "在带刘海的 MacBook 显示器上，将内容拖到刘海下缘。") {
                        SettingsInlineSwitch(title: "拖放到刘海", isOn: $controller.dropToNotch)
                    }
                } suboptions: {
                    Picker("高亮时机", selection: $controller.notchHighlight) {
                        ForEach(ShelfNotchHighlight.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.disabled(!controller.dropToNotch)
                }
            }
            SettingsCard {
                activationRow("默认架子位置", symbol: "rectangle.inset.filled", detail: "适用于未通过晃动或按键创建的窗口。") {
                    Picker("默认架子位置", selection: $controller.defaultPosition) {
                        ForEach(ShelfDefaultPosition.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.labelsHidden()
                }
                Divider()
                activationRow("添加文件的行为", symbol: "document.badge.plus", detail: "适用于剪贴板快捷键、菜单栏和刘海投放。") {
                    Picker("添加文件的行为", selection: $controller.addBehavior) {
                        ForEach(ShelfAddBehavior.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.labelsHidden()
                }
                Divider()
                activationRow("已忽略应用程序", symbol: "rectangle.slash", detail: "从这些应用拖动时，暂停自动激活与刘海投放。") {
                    Button(editingIgnoredApps ? "完成" : "编辑…") { editingIgnoredApps.toggle() }
                }
                if editingIgnoredApps { ignoredApplications }
            }
            SettingsCard {
                SettingsRow("默认复制到目标", detail: "关闭时遵循 macOS 拖放规则：同卷默认移动，按 Option 复制。移动由目标应用执行。") {
                    Toggle("默认复制到目标", isOn: $controller.copyByDefault).labelsHidden()
                }
                SettingsRow("拖出后保持打开", detail: "关闭时，目标接收成功后关闭暂存架；取消或拒绝时保留。") {
                    Toggle("拖出后保持打开", isOn: $controller.keepOpen).labelsHidden()
                }
                SettingsRow("最近与固定", detail: "最近 10 个暂存架可从菜单栏重新打开；固定架持续保留。清空与移除只影响暂存记录，不删除源文件。") { EmptyView() }
                if !controller.error.isEmpty { Text(controller.error).foregroundStyle(.red) }
            }
        }
    }

    private func activationRow<Control: View>(_ title: String, symbol: String, detail: String? = nil,
                                               @ViewBuilder control: @escaping () -> Control) -> some View {
        SettingsRow {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18).accessibilityHidden(true)
                SettingsRowLabel(title: title, detail: detail)
            }
        } control: { control() }
    }

    private var ignoredApplications: some View {
        SettingsListCard(title: "已忽略应用程序", detail: "按应用保存，移除后恢复自动激活。") {
            SettingsIconButton("添加应用", symbol: "plus", action: addIgnoredApplications)
        } content: {
            if controller.ignoredApps.isEmpty {
                SettingsListEmptyState(title: "没有忽略的应用")
            } else {
                SettingsCompactList(items: controller.ignoredApps.keys.sorted(), id: \.self) { id in
                    SettingsExcludedApplicationRow(id: id, name: controller.ignoredApps[id] ?? id) {
                        controller.ignoredApps.removeValue(forKey: id)
                    }
                }
            }
        }
    }

    private func addIgnoredApplications() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            guard let id = Bundle(url: url)?.bundleIdentifier else { continue }
            controller.ignoredApps[id] = FileManager.default.displayName(atPath: url.path)
        }
    }
}


private struct DropShelfFolderPreferences: View {
    let screenshots: ScreenshotLibrary
    @ObservedObject var downloads: DownloadsController
    @ObservedObject var shelves: DropShelfController
    @StateObject private var screenshotFolders: ViewObservation

    init(screenshots: ScreenshotLibrary, downloads: DownloadsController, shelves: DropShelfController) {
        self.screenshots = screenshots
        self.downloads = downloads
        self.shelves = shelves
        _screenshotFolders = StateObject(wrappedValue: ViewObservation([
            ViewObservation.changes(screenshots.$scopes),
            ViewObservation.changes(screenshots.$unavailableScopePaths)
        ]))
    }

    var body: some View {
        SettingsPageSections {
            ScreenshotFolderSettings(library: screenshots, paths: screenshots.scopes.map(\.path),
                                     unavailablePaths: screenshots.unavailableScopePaths, suggestedFolder: screenshots.suggestedFolder,
                                     anchor: DropShelfModule.screenshotFolder, title: "截图文件夹",
                                     detail: "与截图管理共用目录。加入暂存架时只识别截图和录屏。")
            SettingsCard {
                groupingTimeout("截图分组超时", seconds: $shelves.screenshotGroupingSeconds)
            }
            SettingsCard(anchor: DropShelfModule.downloadFolder) {
                DownloadsFolderSettingRow(controller: downloads, folderPath: downloads.folder?.path)
                Divider()
                groupingTimeout("下载分组超时", seconds: $shelves.downloadGroupingSeconds)
                if !downloads.error.isEmpty { SettingsDescription(downloads.error) }
            }
        }
        .onAppear(perform: screenshots.checkFolders)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            screenshots.checkFolders()
        }
    }

    private func groupingTimeout(_ title: String, seconds: Binding<Int>) -> some View {
        let range = DropShelfController.groupingSecondsRange
        let value = Binding(get: { seconds.wrappedValue },
                            set: { seconds.wrappedValue = min(range.upperBound, max(range.lowerBound, $0)) })
        return SettingsRow(title, detail: "距上次自动加入超过此时长后会新建暂存架。") {
            HStack(spacing: 6) {
                TextField(title, value: value, format: .number)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 64)
                Text("秒").foregroundStyle(.secondary)
            }
        }
    }

}

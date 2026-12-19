#if KEYLANE_LOCAL_STORE_TEST
import AppKit
import KeylaneCore
import SwiftUI
import UniformTypeIdentifiers

struct PrebuiltExtensionPreferences: View {
    @ObservedObject var controller: PrebuiltExtensionInbox
    @ObservedObject var store: ExtensionStoreController
    @State private var choosingFolder = false
    @State private var folderError = false
    @State private var repository = ""
    @State private var build: Task<Void, Never>?
    @State private var buildStatus: String?

    var body: some View {
        SettingsGroup("本地扩展") {
            SettingsRow("从 GitHub 安装", detail: buildStatus ?? "填写公开仓库或扩展目录的 GitHub 链接。仅构建信任的源码。") {
                TextField("owner/repo", text: $repository).frame(width: 180).disabled(build != nil)
                if let build {
                    Button("取消") { build.cancel() }
                } else {
                    Button("安装…") {
                        let input = repository
                        buildStatus = "正在准备源码…"
                        build = Task { @MainActor in
                            buildStatus = await store.buildGitHub(input)
                            build = nil
                        }
                    }.disabled(repository.isEmpty)
                }
            }
            SettingsRow("从文件夹导入", detail: "选择包含 package.json 和已构建命令的文件夹。") {
                Button("选择文件夹…") { choosingFolder = true }
            }
            SettingsRow("从 Raycast 导入", detail: "检查 Raycast 和 Raycast X 的已安装扩展，选择要导入的项目。") {
                Button("检查扩展…") { controller.start(.discover) }
            }
            if controller.busy {
                SettingsRow("正在处理…") { ProgressView().controlSize(.small) }
            } else if let status = controller.status {
                SettingsRow("导入状态", detail: status) { EmptyView() }
            }
        }
        .disabled(!store.developerMode || controller.busy)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            guard store.developerMode else { return }
            switch result {
            case .success(let url): controller.start(.folder(url))
            case .failure: folderError = true
            }
        }
        .alert("无法读取所选文件夹", isPresented: $folderError) { Button("好") {} }
        .sheet(isPresented: Binding(get: { !controller.choices.isEmpty && store.developerMode },
                                    set: { if !$0 { controller.choices = [] } })) {
            PrebuiltChooser(items: controller.choices) { selected in
                if store.developerMode { controller.start(.selected(selected)) }
            }
        }
        .onDisappear { build?.cancel() }
        .onAppear { if store.developerMode { controller.start(.reload) } }
        .onChange(of: store.developerMode) { _, enabled in
            if enabled { controller.start(.reload) } else { build?.cancel(); controller.choices = [] }
        }

        if store.developerMode, let name = store.trial.name {
            let trialID = store.trial.id
            SettingsGroup("本次试用 · " + name) {
                SettingsRow(store.trial.status) {
                    Button(store.trial.active ? "停用" : "取消") { store.stopTrial() }
                }
                if let session = store.trial.session, !store.trial.active {
                    ForEach(session.commands, id: \.name) { command in
                        SettingsRow(PrebuiltTrial.label(command.title), detail: command.name) { EmptyView() }
                    }
                    SettingsRow("确认试用", detail: "仅限本次启动。只试用无参数、无需必填设置的无界面命令，只允许返回文字提示。请仅启用可信来源。") {
                        Button("启用以上命令") { store.confirmTrial(trialID) }.disabled(store.trial.busy)
                    }
                }
            }
        }
        if store.developerMode && !controller.packages.isEmpty {
            SettingsListCard(title: "已导入（\(controller.packages.count)）", detail: "导入不会自动启用。一次只能试用一个包，退出后失效。") {
                SettingsIconButton("刷新", symbol: "arrow.clockwise") { controller.start(.reload) }
                SettingsIconButton("在访达中显示", symbol: "folder") { NSWorkspace.shared.open(controller.inbox) }
            } content: {
                SettingsCompactList(items: controller.packages, id: \.name) { item in
                    SettingsCompactItemRow(title: item.title, symbol: "shippingbox",
                                           detail: "\(item.name) · \(item.commands.count) 个命令") {
                        Button("检查可试用命令") { store.prepareTrial(item) }
                            .disabled(!store.backendReady || store.trial.name != nil)
                    }
                }
            }.disabled(controller.busy)
        }
    }
}

private struct PrebuiltChooser: View {
    typealias Item = RaycastPrebuiltImport.Item
    let items: [Item]
    let confirm: (Set<Item>) -> Void
    @State private var selected: Set<Item>
    @Environment(\.dismiss) private var dismiss

    init(items: [Item], confirm: @escaping (Set<Item>) -> Void) {
        self.items = items
        self.confirm = confirm
        _selected = State(initialValue: Set(items))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("从 Raycast 导入").font(.title2.bold())
            SettingsDescription("只复制选中的扩展包，不导入账号和设置，不自动运行。")
            List(items, id: \.name) { item in
                Toggle(isOn: Binding(get: { selected.contains(item) }, set: { on in
                    if on { selected.insert(item) } else { selected.remove(item) }
                })) {
                    SettingsRow(item.title, detail: item.name) { SettingsDescription("\(item.commands.count) 个命令") }
                }.toggleStyle(.checkbox)
            }
            HStack {
                Button(selected.count == items.count ? "取消全选" : "全选") {
                    selected = selected.count == items.count ? [] : Set(items)
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("导入所选（\(selected.count)）") { confirm(selected) }
                    .keyboardShortcut(.defaultAction).disabled(selected.isEmpty)
            }
        }.padding(20).frame(width: 480, height: 420)
    }
}
#endif

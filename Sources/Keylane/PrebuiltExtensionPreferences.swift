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

    var body: some View {
        SettingsGroup("本地扩展") {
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
        .onAppear { if store.developerMode { controller.start(.reload) } }
        .onChange(of: store.developerMode) { _, enabled in
            if enabled { controller.start(.reload) } else { controller.choices = [] }
        }

        if store.developerMode && !controller.packages.isEmpty {
            SettingsListCard(title: "已导入（\(controller.packages.count)）", detail: "仅保存在本地，尚未注册为可运行命令。") {
                SettingsIconButton("刷新", symbol: "arrow.clockwise") { controller.start(.reload) }
                SettingsIconButton("在访达中显示", symbol: "folder") { NSWorkspace.shared.open(controller.inbox) }
            } content: {
                SettingsCompactList(items: controller.packages, id: \.name) { item in
                    SettingsCompactItemRow(title: item.title, symbol: "shippingbox",
                                           detail: "\(item.name) · \(item.commands.count) 个命令") {
                        SettingsDescription("未启用")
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

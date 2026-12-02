import SwiftUI
import KeylaneCore

struct CloudSyncSettings: View {
    @ObservedObject var sync: CloudSyncController
    var body: some View {
        SettingsPageSections {
            SettingsGroup("同步状态") {
                SettingsRow("iCloud Drive 文件夹", detail: sync.folderName) {
                    Button("选择文件夹…") { sync.chooseFolder() }
                }
                SettingsRow("自动同步", detail: sync.status) {
                    Button("立即同步") { sync.syncNow() }.disabled(!sync.enabled || sync.busy)
                }
                if let last = sync.lastSync {
                    SettingsRow("上次同步") { Text(last, style: .relative).foregroundStyle(.secondary) }
                }
            }
            SettingsGroup("同步内容") {
                ForEach(SyncCategory.allCases, id: \.self) { category in
                    SettingsRow(category.title, detail: detail(category)) {
                        if let count = sync.counts[category] { Text("\(count)").foregroundStyle(.secondary).monospacedDigit() }
                        Toggle(category.title, isOn: Binding(get: { sync.categories.contains(category) }, set: { sync.setCategory(category, enabled: $0) }))
                            .labelsHidden().toggleStyle(.switch)
                    }
                }
            }
            if !sync.pendingShortcuts.isEmpty {
                SettingsGroup("待批准的全局快捷键") {
                    ForEach(sync.pendingShortcuts) { candidate in
                        SettingsRow(sync.shortcutTitle(candidate), detail: "命令：" + candidate.command + "\n本机：" + (candidate.localBinding?.label ?? "未绑定") + "；同步候选：" + (candidate.shortcut?.label ?? "移除绑定") + (candidate.invalidReceipt == nil ? "\n批准前保留本机现有绑定。" : "\n收到无效更新，请先在本机快捷键设置中调整。")) {
                            Button(candidate.shortcut == nil ? "核对移除…" : "核对并批准…") { sync.reviewShortcut(candidate) }
                                .disabled(candidate.invalidReceipt != nil)
                        }
                    }
                }
            }
            if !sync.devices.isEmpty {
                SettingsGroup("已同步的设备") {
                    ForEach(sync.devices, id: \.device) { device in
                        SettingsRow(device.deviceName + (device.device == sync.devices.first?.device ? "（本机）" : ""), detail: "最近更新：" + device.updated.formatted(date: .abbreviated, time: .shortened)) { EmptyView() }
                    }
                }
            }
            SettingsGroup("保留在本机") {
                SettingsRow("密码、API 密钥与权限", detail: "系统权限、目录授权、本机索引、脚本和截图文件不会上传。Apple 备忘录由其自身的 iCloud 设置管理。") { EmptyView() }
                SettingsRow("数据与冲突", detail: "开启后合并现有资料；手动删除会同步到其他设备，剪贴板自动过期只清理本机。关闭开关保留本机与云端资料。发生覆盖时会保留本机旧内容及条目标识。") { EmptyView() }
                SettingsRow("同步投影副本", detail: "同步覆盖前保留的可同步字段；不含聊天附件、连接和项目目录授权。") { Button("查看同步副本") { sync.revealRecovery(.syncProjection) } }
                SettingsRow("完整聊天与项目副本", detail: "仅保留在这台 Mac，包含原有聊天附件、连接和项目目录授权，不上传到 iCloud。") { Button("查看完整副本") { sync.revealRecovery(.completeConversation) } }
                SettingsRow("iCloud Drive 隐私", detail: "同步文件包含你选择的内容；有权访问共享文件夹的人可以读取。iCloud 的传输与账户保护由 Apple 提供。") { EmptyView() }
            }
        }.settingsAnchor(SettingsItem.cloudSync)
            .confirmationDialog("批准同步全局快捷键？", isPresented: Binding(
                get: { sync.shortcutApproval != nil },
                set: { if !$0 { sync.shortcutApproval = nil } }
            ), titleVisibility: .visible, presenting: sync.shortcutApproval) { candidate in
                Button(candidate.shortcut == nil ? "批准移除" : "批准此组合键") { sync.approveShortcut(candidate) }
                Button("取消", role: .cancel) { sync.shortcutApproval = nil }
            } message: { candidate in Text(sync.shortcutReviewText(candidate)) }
            .onDisappear { sync.shortcutApproval = nil }
    }
    private func detail(_ category: SyncCategory) -> String? {
        if category == .commands { return "远端快捷键先作为候选保留，须在这台 Mac 批准当前命令和准确组合键后才启用。" }
        if category == .clipboard { return "独立选择是否同步文字、富文本、图片及文件引用；不会上传引用的原文件。" }
        if category == .snippets { return "同步内容可查看和手动使用；首次导入或远端修改后，须在本机允许该片段自动展开。" }
        if category == .chats { return "包含对话文字、标题、置顶和项目；聊天附件、项目目录授权和模型连接保留在本机。" }
        if category == .extensions { return "仅同步已支持的显示与操作偏好，不同步采集开关或系统授权。" }
        return nil
    }
}

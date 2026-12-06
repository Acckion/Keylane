import SwiftUI

/// One role manager for both conversation hosts. Applying a role never sends a prompt.
struct AIAgentSheet: View {
    @ObservedObject var controller: AIConversationSession
    @ObservedObject var configuration: AIConfiguration
    @Environment(\.dismiss) private var dismiss
    @State private var draft: AIAgentProfile?
    @State private var pendingDelete: AIAgentProfile?
    @State private var error: String?

    var body: some View {
        Group {
            if let draft {
                AIAgentEditor(profile: draft, controller: controller, configuration: configuration) {
                    self.draft = nil
                }
            } else { catalog }
        }
        .padding(22)
        .frame(width: 480)
        .confirmationDialog("删除这个角色？", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), presenting: pendingDelete) { profile in
            Button("删除角色", role: .destructive) {
                do { try controller.removeAgent(profile.id); error = nil }
                catch { self.error = error.localizedDescription }
            }
        } message: { _ in Text("不会删除对话记录。已绑定该角色的对话将不能继续发送。") }
    }

    private var catalog: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("AI 角色", systemImage: "person.crop.circle").font(.headline)
            Text(controller.canSelectAgent ? "为当前草稿选择角色，不会立即发送。" : "已有消息的对话会保留原角色。要换角色，请新建对话。")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    choice("不使用角色", id: nil)
                    ForEach(controller.agents.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { profile in
                        HStack(spacing: 8) {
                            choice(profile.name, id: profile.id)
                            Button("编辑角色", systemImage: "pencil") { draft = profile }
                                .labelStyle(.iconOnly).buttonStyle(.bordered)
                            Button("删除角色", systemImage: "trash") { pendingDelete = profile }
                                .labelStyle(.iconOnly).buttonStyle(.bordered)
                        }
                    }
                }.padding(2)
            }.frame(maxHeight: 220)
            if let message = error ?? controller.agentLibraryError {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("新建角色", systemImage: "plus") { draft = AIAgentProfile() }
                    .disabled(controller.agentLibraryError != nil)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
    }

    private func choice(_ title: String, id: UUID?) -> some View {
        Button {
            if controller.selectAgent(id) { dismiss() }
        } label: {
            HStack {
                Text(title).lineLimit(1)
                Spacer()
                if controller.currentAgentID == id { Image(systemName: "checkmark") }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.buttonStyle(.bordered).disabled(!controller.canSelectAgent)
    }
}

private struct AIAgentEditor: View {
    @State var profile: AIAgentProfile
    @ObservedObject var controller: AIConversationSession
    @ObservedObject var configuration: AIConfiguration
    let close: () -> Void
    @State private var error: String?

    var body: some View {
        let definitions = controller.agentToolDefinitions()
        let unavailable = profile.toolNames.subtracting(definitions.map(\.name)).sorted()
        VStack(alignment: .leading, spacing: 12) {
            Label("角色配置", systemImage: "person.crop.circle").font(.headline)
            SettingsRow("角色名称") {
                TextField("角色名称", text: $profile.name).labelsHidden().textFieldStyle(.roundedBorder)
            }
            SettingsRow("默认模型") {
                AIModelPicker(configuration: configuration, selection: Binding(
                    get: { profile.defaultModel.map { .model($0.profileID) } ?? .inherit },
                    set: { choice in
                        switch choice {
                        case .inherit: profile.defaultModel = nil
                        case .model(let id):
                            if let model = configuration.state.connections.first(where: { $0.id == id && $0.isConfigured && $0.taskKind == .text }) {
                                profile.defaultModel = .init(model)
                            }
                        case .lastUsed: break
                        }
                    }
                ), inheritTitle: "跟随入口默认模型")
            }
            if let saved = profile.defaultModel,
               !configuration.state.connections.contains(where: { $0.isConfigured && AIChatRecord.ModelReference($0) == saved }) {
                SettingsDescription("原默认连接已变更或不可用，请重新选择模型。")
            }
            SettingsTitle("角色指令")
            TextEditor(text: $profile.instructions)
                .font(.body).frame(height: 88).padding(5)
                .scrollContentBackground(.hidden)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel("角色指令")
            SettingsTitle("可用工具")
            SettingsDescription("未勾选的工具不会提供给模型。勾选不会授予系统权限，也不会跳过确认。")
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if definitions.isEmpty && unavailable.isEmpty { SettingsDescription("当前没有可配置的工具。") }
                    ForEach(definitions, id: \.name) { tool in
                        Toggle(tool.title, isOn: toolBinding(tool.name)).help(tool.name)
                    }
                    ForEach(unavailable, id: \.self) { name in
                        Toggle("\(name)（当前不可用）", isOn: toolBinding(name))
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(3)
            }.frame(height: 118)
            if let error { Text(error).font(.caption).foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button("取消", action: close).keyboardShortcut(.cancelAction)
                Button("保存角色") {
                    do { try controller.saveAgent(profile); close() }
                    catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
                    .disabled(profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func toolBinding(_ name: String) -> Binding<Bool> {
        Binding(get: { profile.toolNames.contains(name) }, set: { enabled in
            if enabled { profile.toolNames.insert(name) } else { profile.toolNames.remove(name) }
        })
    }
}

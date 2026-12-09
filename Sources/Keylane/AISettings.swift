import AppKit
import Combine
import KeylaneCore
import SwiftUI

enum AIModule {
    static let toolInstructions = AIInstructionDefinition("File path tools require an explicitly authorized root. Read only after native approval; continue private pages with the current request's keylane_read_result cursor. Continuation reads the original version/snapshot, not the latest file. Search-reference tools and path tools use separate authorization and arguments. Do not infer success from a denied or unconfirmed operation.")
    static let models = SettingsItem(id: "ai-models", page: "ai-models", title: "模型与提供方",
                                     keywords: "AI 模型 提供方 接口 API 密钥 Keychain 流式 Ollama")

    static let textCommandsItem = SettingsItem(id: "ai-text-commands", page: "ai-text-commands", title: "AI 命令",
                                               keywords: "润色 摘要 自定义 提示词 导入 快捷键 polish summarize")
    static let fileAccess = SettingsItem(id: "ai-file-access", page: "ai", title: "AI 文件访问", keywords: "AI 文件 目录 授权 Read Glob Grep Write")

    static let interactions = SettingsItem(id: "ai-interactions", page: "ai", title: "Quick AI 与聊天",
                                           keywords: "Tab 回车 发送 备选命令 窗口置顶")

    /// The production command-to-draft route is testable without creating the user's Model/stores.
    @discardableResult
    static func attachResourceContext(to composer: AIConversationComposer, source: AIActionSource,
                                      commandID: CommandID, registry: LauncherModuleRegistry,
                                      disabledCommands: AnyPublisher<Set<String>, Never>, enabled: AnyPublisher<Bool, Never>,
                                      available: @escaping () -> Bool) -> Bool {
        guard available(), registry.moduleOwningCommand(commandID) == source.moduleID else { return false }
        let guarded = registry.guardedAIContextSource(source)
        let availability = Publishers.Merge3(
            disabledCommands.map { !$0.contains(commandID.rawValue) },
            registry.availabilityChanges.map { [weak registry] in registry?.isCommandModuleEnabled(commandID) == true },
            enabled
        ).eraseToAnyPublisher()
        composer.loadResourceReaders([.init(source: guarded, available: available)], availability: availability)
        return true
    }

    static func make(model: Model) -> LauncherModule {
        let configuration = model.aiSettings
        let interaction = model.aiInteraction
        let runtime = model.aiRuntime
        let historyURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Keylane/AI/history.sqlite")
        let quickAI = AIConversationSession(configuration: configuration, runtime: runtime,
                                        history: AIConversationRepository(url: historyURL), agentLibrary: AIAgentLibrary(), preferredQuickModel: { interaction.preferredModelID })
        quickAI.configureTools(preferences: interaction, discovery: AIFileToolProvider.discovery) { [weak model, weak quickAI] in
            guard let model, let quickAI else { return [] }
            let tools = (model.launcherModules?.availableAITools ?? []) + AIFileToolProvider.registrations(
                preferences: model.aiFileAccess, project: quickAI.currentProject,
                currentProject: { [weak quickAI] in quickAI?.currentProject }, index: model.fileSearch.aiToolIndexSource()) + [AILocalCommandTool.registration, AIPublicWebTool.registration()]
                + model.extensionStore.aiToolRegistrations(configuration: configuration, runtime: runtime)
            return tools.map { registration in
                var copy = registration
                if copy.owner == nil { copy.owner = .init(rawValue: "keylane.ai"); copy.ownerTitle = "AI"; copy.moduleInstructions = toolInstructions }
                return copy
            }
        }
        let chat = AIChatWindow(controller: quickAI, configuration: configuration, interaction: interaction,
                                appearance: model.$appearance.eraseToAnyPublisher())
        let openChat: (String?) -> Void = { [weak model] initialQuery in
            guard let model, configuration.state.enabled else { return }
            let fromQuickAI = model.pageID == QuickAILauncher.pageID
            chat.show(draft: initialQuery ?? (fromQuickAI ? model.query : ""), restoreLatest: !fromQuickAI && initialQuery == nil,
                      activation: model.windowActivationBehavior) {
                (NSApp.delegate as? Delegate)?.hideLauncher()
                if fromQuickAI { model.pageID = .root }
            }
        }
        model.canAttachModuleAIContext = { [weak quickAI] in quickAI?.canAttachModuleContext == true }
        model.attachModuleAIContext = { [weak model, weak quickAI] source, commandID in
            guard let model, let quickAI, let registry = model.launcherModules,
                  model.canAttachModuleAIContext(),
                  registry.moduleOwningCommand(commandID) == source.moduleID, !model.disabledCommands.contains(commandID.rawValue) else { return false }
            guard attachResourceContext(to: quickAI.composer, source: source, commandID: commandID, registry: registry,
                disabledCommands: model.$disabledCommands.eraseToAnyPublisher(),
                enabled: configuration.$state.map(\.enabled).eraseToAnyPublisher(),
                available: { [weak model, weak registry] in
                    guard let model, let registry else { return false }
                    return configuration.state.enabled && registry.isCommandModuleEnabled(commandID) && !model.disabledCommands.contains(commandID.rawValue)
                }) else { return false }
            if quickAI.isInChat { openChat("") }
            else { model.openPageWithExistingDraft(QuickAILauncher.pageID) }
            return true
        }
        model.continueModuleAIAction = { [weak model, weak quickAI] context, answer in
            guard let model, let quickAI, configuration.state.enabled, !quickAI.loadingChat,
                  quickAI.composer.attachActionResult(context, answer: answer) else { return false }
            if quickAI.isInChat { openChat(nil) }
            else { model.openPageWithExistingDraft(QuickAILauncher.pageID) }
            return true
        }
        model.dictation.deliverAI = { [weak model, weak quickAI] text, prefersChat in
            guard let model, let quickAI else { return }
            guard configuration.state.enabled, configuration.state.connection(for: .quick) != nil || prefersChat || quickAI.isInChat else {
                _ = DictationDelivery.copy(text)
                model.openSettings(page: "ai-models")
                return
            }
            if prefersChat || quickAI.isInChat {
                // An explicit empty seed opens the current draft without asynchronously restoring history.
                openChat("")
            } else {
                let draft = quickAI.composer
                _ = draft.appendDictation(text, for: draft.draftID)
                model.openPageWithExistingDraft(QuickAILauncher.pageID)
                return
            }
            _ = quickAI.composer.appendDictation(text, for: quickAI.composer.draftID)
        }
        model.openAIChatLink = { [weak model, weak quickAI] id in
            guard let model, let quickAI, configuration.state.enabled,
                  !model.disabledCommands.contains(QuickAILauncher.commandID.rawValue),
                  model.launcherModules?.isCommandModuleEnabled(QuickAILauncher.commandID) == true else { return }
            if quickAI.isInChat {
                quickAI.openChat(id)
                openChat(nil)
            } else {
                model.openPage(QuickAILauncher.pageID, origin: .menu, initialQuery: "")
                quickAI.openChat(id)
                (NSApp.delegate as? Delegate)?.revealLauncherDestination()
            }
        }
        let quickCommand = LauncherModule.Command(declaration: .init(
            id: QuickAILauncher.commandID, title: "Quick AI", detail: "向已配置的模型提问", symbol: "sparkles",
            keywords: ["ask", "AI", "快速问答", "询问 AI"], destination: .action, settingsPage: "ai"
        ), available: { configuration.state.connection(for: .quick) != nil }, acceptsFallbackQuery: true,
            fallbackAvailable: { interaction.rootFallback }, arguments: .init(count: 0...1) { [weak model] origin, arguments in
                if quickAI.isInChat {
                    let draft = arguments.first.flatMap(quickAI.consumeEntry)
                    if draft == "" { model?.query = "" }
                    openChat(draft)
                } else {
                    if quickAI.turns.isEmpty, let id = interaction.preferredModelID { _ = quickAI.chooseModel(id, behavior: .forkContinuation, automatic: true) }
                    model?.openPage(QuickAILauncher.pageID, origin: origin, initialQuery: arguments.first)
                }
            })
        let chatCommand = LauncherModule.Command(declaration: .init(
            id: .init(rawValue: "ai-chat"), title: "AI Chat", detail: "打开独立聊天窗口", symbol: "bubble.left.and.bubble.right",
            keywords: ["chat", "AI", "聊天", "对话"], destination: .action, settingsPage: "ai"
        ), available: { configuration.state.enabled }, arguments: .init(count: 0...1) { _, arguments in openChat(arguments.first) })
        let textSession = AITextCommandSession(configuration: configuration, runtime: runtime)
        let library = CustomAICommandLibrary()
        let textCommands = AITextCommandLauncher.commands(model: model, session: textSession)
        return LauncherModule(id: .init(rawValue: "keylane.ai"), origin: .application,
                              title: "AI", symbol: "sparkles", commands: [quickCommand, chatCommand] + textCommands,
                              aiActions: AITextCommand.allCases.map { .init(commandID: .init(rawValue: $0.id), title: $0.title, instructions: $0.instructions) },
                              providers: [AITextCommandLauncher.customCommands(model: model, session: textSession, library: library)],
                              pages: [AIActionLauncher.page(model: model), QuickAILauncher.page(model: model, controller: quickAI, openChat: { openChat(nil) }),
                                      AITextCommandLauncher.page(model: model, session: textSession, library: library)], settings: [
            .init(id: "ai", title: "AI", symbol: "sparkles", subtitle: "管理 AI 模型、连接与访问凭据。",
                  order: 0, items: [interactions, fileAccess],
                  titlebar: .init(title: "启用 AI",
                                  enabled: Binding(get: { configuration.state.enabled }, set: configuration.setEnabled),
                                  updates: configuration.$state.map(\.enabled).removeDuplicates().eraseToAnyPublisher()),
                  sidebarGroup: .builtInExtension,
                  content: { [weak model] in
                      guard let model else { return AnyView(EmptyView()) }
                      return AnyView(AISettingsHome(model: model))
                  }),
            .init(id: models.page, title: models.title, symbol: "cpu",
                  subtitle: "管理模型、连接与访问凭据。", order: 9, items: [models], parentID: "ai",
                  content: { AnyView(AIModelSettings(configuration: configuration, runtime: runtime)) }),
            .init(id: textCommandsItem.page, title: textCommandsItem.title, symbol: "sparkles",
                  subtitle: "管理内置与自定义 AI 命令。", order: 9, items: [textCommandsItem], parentID: "ai",
                  content: { [weak model] in
                      guard let model else { return AnyView(EmptyView()) }
                      return AnyView(SettingsPageSections {
                          ExtensionCommandPreferences(model: model, commands: textCommands)
                          CustomAICommandSettings(model: model, library: library, configuration: configuration)
                              .settingsAnchor(textCommandsItem)
                      })
                  })
        ], searchUpdates: [
            ViewObservation.changes(configuration.$state.map(\.routeAvailability)),
            ViewObservation.changes(configuration.$state.map(\.isAvailable)),
            ViewObservation.changes(configuration.$state.map(\.enabled)),
            ViewObservation.changes(configuration.$state.map(\.availableConnectionIDs)),
            ViewObservation.changes(library.$commands),
            ViewObservation.changes(interaction.$rootFallback),
            ViewObservation.changes(interaction.$rootTab)
        ], dynamicCommandSettings: .init(model: model, items: { library.commands }, title: \.title,
                                        commandID: \.commandID, settingsPage: textCommandsItem.page,
                                        updates: { [ViewObservation.changes(library.$commands)] },
                                        entry: { $0.settingsEntry(model: $1) })).withAIInstructions(toolInstructions.text)
    }
}

private struct AISettingsHome: View {
    let model: Model

    var body: some View {
        SettingsPageSections {
            SettingsGroup {
                link(AIModule.models)
                Divider()
                link(AIModule.textCommandsItem)
            }
            AIInteractionSettings(preferences: model.aiInteraction, configuration: model.aiSettings).settingsAnchor(AIModule.interactions)
            AIFileToolSettings(preferences: model.aiFileAccess)
        }
    }

    private func link(_ item: SettingsItem) -> some View {
        Button { model.settingsPage = item.page } label: {
            SettingsRow(item.title) {
                Image(systemName: "chevron.forward").imageScale(.small).foregroundStyle(.secondary)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private struct AIInteractionSettings: View {
    @ObservedObject var preferences: AIInteractionPreferences
    @ObservedObject var configuration: AIConfiguration

    var body: some View {
        SettingsGroup("Quick AI 与聊天") {
            SettingsPicker("Quick AI 首选操作", selection: $preferences.primaryAction) {
                Text("粘贴到当前应用").tag(QuickAIPrimaryAction.paste)
                Text("复制回复").tag(QuickAIPrimaryAction.copy)
            }
            Divider()
            ForEach(QuickAIModelPreference.allCases, id: \.self) { preference in
                SettingsRow("自动模型 · " + preference.title, detail: "可为此偏好指定模型；未指定时使用 Quick AI 默认模型。") {
                    AIModelPicker(configuration: configuration, selection: Binding(get: {
                        preferences.preferenceModels[preference.rawValue].flatMap(UUID.init(uuidString:)).map(AIModelChoice.model) ?? .inherit
                    }, set: { choice in
                        if case let .model(id) = choice { preferences.preferenceModels[preference.rawValue] = id.uuidString }
                        else { preferences.preferenceModels.removeValue(forKey: preference.rawValue) }
                    }), inheritTitle: "Quick AI 默认模型")
                }
                Divider()
            }
            toggle("在主搜索中显示 Quick AI 提示", detail: "没有匹配结果时提供备选命令；启用 Tab 时始终显示右侧快捷提示。", value: $preferences.rootFallback)
            Divider()
            toggle("在主搜索中按 Tab 询问 Quick AI", detail: "直接发送搜索文字，无需再次按回车；有匹配结果时同样可用。", value: $preferences.rootTab)
            Divider()
            SettingsPicker("AI Chat 发送键", selection: $preferences.chatReturn) {
                Text("⌘ Return").tag(false)
                Text("Return").tag(true)
            }
            Divider()
            toggle("AI Chat 窗口置顶", value: $preferences.chatFloating)
            Divider()
            toggle("允许 AI 调用基础工具", detail: "可查询时间、计算、应用与日程。文件访问与创建须另行启用并授权目录；披露、创建、打开应用与运行固定本地命令与读取公开网页均逐次确认。结果发送给所选模型。", value: $preferences.toolsEnabled)
        }
    }

    private func toggle(_ title: String, detail: String? = nil, value: Binding<Bool>) -> some View {
        SettingsRow(title, detail: detail) {
            Toggle(title, isOn: value).labelsHidden().toggleStyle(SettingsSwitchStyle())
        }
    }
}

private struct AIModelSettings: View {
    @ObservedObject var configuration: AIConfiguration
    let runtime: AIRuntime
    @State private var editingConnection: AIConnection?

    var body: some View {
        SettingsPageSections {
            AIModelDefaultsSettings(configuration: configuration).settingsAnchor(AIModule.models)
            AIProviderSetupSettings(configuration: configuration, runtime: runtime)
            AICustomProviderSettings(configuration: configuration)
            AIModelCatalogSettings(configuration: configuration) { editingConnection = $0 }
        }
        .sheet(item: $editingConnection) { draft in
            if draft.protocolKind.isSubscription {
                AISubscriptionAdvanced(connection: draft, configuration: configuration)
            } else { ScrollView {
                let saved = configuration.state.connections.first { $0.id == draft.id }
                AIConnectionEditor(configuration: configuration, runtime: runtime, connection: saved ?? draft,
                                   isNew: saved == nil) { editingConnection = nil }
                    .id(saved != nil)
                    .padding(16)
            }.frame(width: 550, height: 560)
            }
        }
    }
}

private struct AIConnectionEditor: View {
    @ObservedObject var configuration: AIConfiguration
    let runtime: AIRuntime
    let connection: AIConnection
    let isNew: Bool
    let closeDraft: () -> Void
    @State private var draft: AIConnection
    @State private var key = ""
    @State private var hasKey = false
    @State private var status = ""
    @State private var test: Task<Void, Never>?
    @State private var discovery: Task<Void, Never>?
    @State private var discoveredModels: [String] = []
    @State private var discoveredConnection: AIConnection?
    @State private var showsModels = false
    @State private var contextTokens: String
    @State private var confirmRemoval = false
    @State private var confirmKeyDeletion = false

    init(configuration: AIConfiguration, runtime: AIRuntime, connection: AIConnection,
         isNew: Bool, closeDraft: @escaping () -> Void) {
        self.configuration = configuration
        self.runtime = runtime
        self.connection = connection
        self.isNew = isNew
        self.closeDraft = closeDraft
        _draft = State(initialValue: connection)
        _contextTokens = State(initialValue: connection.contextTokens.map(String.init) ?? "")
    }

    var body: some View {
        SettingsGroup {
            SettingsRow("连接名称") {
                TextField("例如，本机 Ollama", text: $draft.name).frame(width: 245)
            }
            Divider()
            SettingsRow("接口地址", detail: "远程服务使用 HTTPS，本机回环服务可使用 HTTP。") {
                TextField("https://example.com/v1", text: $draft.endpoint).frame(width: 245)
            }
            Divider()
            SettingsRow("模型 ID") {
                HStack {
                    TextField("提供方的模型标识", text: $draft.model).frame(width: 170)
                    if discovery != nil {
                        Button("停止", action: cancelDiscovery)
                    } else {
                        Button("同步模型", action: discoverModels)
                            .disabled(!configuration.state.enabled || draft.modelsURL == nil || test != nil)
                    }
                }
            }
            Divider()
            SettingsPicker("响应方式", detail: "流式逐段显示回复，完整响应兼容旧接口。", selection: $draft.mode) {
                Text("流式").tag(AIResponseMode.streaming)
                Text("完整响应").tag(AIResponseMode.complete)
            }
            Divider()
            SettingsRow("在默认模型选项中显示", detail: "已有默认设置及对话仍可使用此连接。") {
                Toggle("在默认模型选项中显示", isOn: Binding(get: { draft.hiddenFromPicker != true },
                    set: { draft.hiddenFromPicker = $0 ? nil : true })).labelsHidden()
            }
            Divider()
            SettingsRow("已知上下文长度", detail: "根据提供方资料填写，留空表示未知。") {
                TextField("Tokens", text: $contextTokens).frame(width: 150)
            }
            Divider()
            capability("支持图像输入", selection: $draft.supportsImages)
            Divider()
            capability("支持工具调用", selection: $draft.supportsTools)
            Divider()
            SettingsRow("连接") {
                HStack {
                    Button(isNew ? "取消" : "关闭", action: closeDraft)
                    if !isNew { Button("移除…") { confirmRemoval = true } }
                    Button("保存连接", action: saveConnection)
                }
            }
            Group {
                Divider()
                SettingsRow("API 密钥", detail: "保存在本机钥匙串。本机服务可留空。") {
                    HStack {
                        SecureField(hasKey ? "已保存，可输入新密钥" : "输入密钥", text: $key).frame(width: 150)
                        if !isNew {
                            Button("保存") { withStatus("密钥已保存。") { try AIConfiguration.saveKey(key, for: connection); configuration.refreshModelCatalogs(runtime: runtime, connection: connection) } }
                                .disabled(key.isEmpty || draft != connection)
                        }
                        if hasKey { Button("删除…") { confirmKeyDeletion = true }.disabled(draft != connection) }
                    }
                }
                if !isNew {
                    Divider()
                    SettingsRow("测试连接", detail: "发送一条简短测试消息，可能计入提供方用量。") {
                        if test != nil { Button("停止") { cancelTest() } }
                        else { Button("发送测试") { startTest() }.disabled(!configuration.state.enabled || draft != connection || discovery != nil) }
                    }
                }
            }
            if !status.isEmpty {
                Divider()
                SettingsRow("状态", detail: status) { EmptyView() }
            }
        }
        .task(id: connection) { if !isNew { hasKey = AIConfiguration.hasKey(for: connection) } }
        .onChange(of: configuration.state) { _, state in
            cancelTest()
            if !state.enabled { cancelDiscovery(); showsModels = false }
        }
        .onChange(of: draft.endpoint) { _, _ in cancelDiscovery(); key = "" }
        .onChange(of: key) { _, _ in cancelDiscovery() }
        .onDisappear { cancelTest(); cancelDiscovery(); key = "" }
        .sheet(isPresented: $showsModels) {
            AIModelDiscoveryList(models: discoveredModels, choose: { draft.model = $0 },
                                 chooseAll: isNew || discoveredConnection != connection || draft != connection ? nil : {
                guard let target = discoveredConnection else { return }
                let count = configuration.addProviderModels(discoveredModels, from: connection, discoveredUsing: target)
                status = "已加入 \(count) 个模型。"
            })
        }
        .confirmationDialog("移除此连接及其钥匙串密钥？", isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button("移除连接", role: .destructive) {
                do { try configuration.remove(connection); closeDraft() }
                catch { status = error.localizedDescription }
            }
        }
        .confirmationDialog("删除此连接的钥匙串密钥？", isPresented: $confirmKeyDeletion, titleVisibility: .visible) {
            Button("删除密钥", role: .destructive) { withStatus("密钥已删除。") { try AIConfiguration.deleteKey(for: connection) } }
        }
    }

    private func saveConnection() {
        let tokens = contextTokens.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tokens.isEmpty && Int(tokens).map({ $0 > 0 }) != true {
            status = "上下文长度须为正整数。"
            return
        }
        var edited = draft
        edited.contextTokens = Int(tokens)
        guard edited.isValidConfiguration else { status = "请填写有效的接口地址和模型 ID。"; return }
        if isNew && !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            do { try AIConfiguration.saveKey(key, for: edited) }
            catch { status = error.localizedDescription; return }
        }
        guard configuration.save(edited, selectAsDefault: false),
              let saved = configuration.state.connections.first(where: { $0.id == edited.id }) else {
            if isNew { try? AIConfiguration.deleteKey(for: edited) }
            status = "请填写有效的接口地址和模型 ID。"
            return
        }
        draft = saved
        key = ""
        status = "连接已保存。"
        if !isNew { closeDraft() }
    }

    private func capability(_ title: String, selection: Binding<Bool?>) -> some View {
        SettingsPicker(title, selection: selection) {
            Text("未知").tag(nil as Bool?)
            Text("是").tag(Optional(true))
            Text("否").tag(Optional(false))
        }
    }

    private func cancelDiscovery() {
        discoveredConnection = nil
        showsModels = false
        guard let discovery else { return }
        discovery.cancel()
        self.discovery = nil
        status = "同步已停止。"
    }

    private func discoverModels() {
        let target = draft
        let original = isNew ? nil : connection
        let enteredKey = key
        status = "正在同步模型…"
        discovery = Task { @MainActor in
            do {
                let models = try await runtime.listModels(connection: target) {
                    try AIConfiguration.discoveryKey(for: $0, original: original, enteredKey: enteredKey)
                }
                guard !Task.isCancelled else { return }
                discoveredModels = models
                // A draft key is only valid for this discovery, not for saved bulk clones.
                discoveredConnection = enteredKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? target : nil
                showsModels = !models.isEmpty
                status = models.isEmpty ? "接口未返回可选模型，可手动填写模型 ID。" : "已找到 \(models.count) 个模型。"
            } catch {
                guard !Task.isCancelled else { return }
                status = "同步失败：\(error.localizedDescription)"
            }
            discovery = nil
        }
    }

    private func withStatus(_ success: String, operation: () throws -> Void) {
        cancelTest()
        do { try operation(); key = ""; status = success; hasKey = AIConfiguration.hasKey(for: connection) }
        catch { status = error.localizedDescription }
    }

    private func cancelTest() {
        guard let test else { return }
        test.cancel()
        self.test = nil
        status = "测试已停止。"
    }

    private func startTest() {
        let target = connection
        status = "正在测试连接…"
        test = Task { @MainActor in
            do {
                _ = try await runtime.generate(connection: target, readKey: { try AIConfiguration.key(for: $0) }, messages: [
                    AIMessage(role: .user, content: "Reply with OK.")
                ]) { _ in }
                guard !Task.isCancelled else { return }
                status = "模型已成功响应。"
            } catch {
                guard !Task.isCancelled else { return }
                status = error.localizedDescription
            }
            test = nil
        }
    }
}

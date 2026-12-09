import KeylaneCore
import Combine
import Foundation

final class AIConversationSession: ObservableObject {
    typealias Turn = AIConversationTurn

    @Published private(set) var turns: [Turn] = []
    let composer = AIConversationComposer()
    let toolApproval = AIToolApprovalBroker()
    private var toolSource: @MainActor (AIToolRecipient?) -> [AIToolRegistration] = { _ in [] }
    private var toolEnabled: () -> Bool = { false }
    private var toolChanges: AnyCancellable?
    private var toolDiscovery: (@MainActor ([AIToolRegistration]) -> AIToolRegistration)?
    @Published private(set) var toolSelection = AICapabilitySelection()
    struct ToolCapability: Identifiable {
        let id: ModuleID
        let title: String
    }
    @MainActor var toolCapabilities: [ToolCapability] {
        var seen = Set<ModuleID>()
        return agentScopedTools(toolSource(currentConnection?.toolRecipient)).compactMap { tool in
            guard let owner = tool.owner, seen.insert(owner).inserted else { return nil }
            return ToolCapability(id: owner, title: tool.ownerTitle ?? owner.rawValue)
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
    @MainActor func setToolCapability(_ id: ModuleID, enabled: Bool) {
        let next = toolSelection.setting(id, enabled: enabled, available: Set(toolCapabilities.map(\.id)))
        guard next != toolSelection else { return }
        stop()
        toolSelection = next
    }
    @MainActor func resetToolCapabilities() {
        guard toolSelection != AICapabilitySelection() else { return }
        stop(); toolSelection = .init()
    }
    @MainActor private func agentScopedTools(_ registrations: [AIToolRegistration]) -> [AIToolRegistration] {
        let agent = currentAgent
        guard currentAgentID == nil || agent != nil else { return [] }
        return registrations.filter { agent?.toolNames.contains($0.definition.name) ?? true }
    }

    @MainActor private func selectedTools(for recipient: AIToolRecipient?) -> [AIToolRegistration] {
        let tools = agentScopedTools(toolSource(recipient)).filter { toolSelection.permits($0.owner) }
        // An Agent cannot advertise an additional discovery capability it did not select.
        guard currentAgentID == nil, !tools.isEmpty, let toolDiscovery else { return tools }
        return tools + [toolDiscovery(tools)]
    }
    @MainActor private func requestToolCatalog(supportsTools: Bool?, recipient: AIToolRecipient?) throws -> [AIToolRegistration] {
        guard toolEnabled() else { return [] }
        let selected = selectedTools(for: recipient)
        guard selected.isEmpty || supportsTools != false else { throw AIResponseError.toolsUnavailable }
        guard selected.allSatisfy({ $0.available() }) else { throw AIActionError.unavailable }
        return selected
    }
    @MainActor func toolRegistrationsForRequest(supportsTools: Bool?) throws -> [AIToolRegistration] {
        try requestToolCatalog(supportsTools: supportsTools, recipient: currentConnection?.toolRecipient).map { $0.forRun() }
    }

    @MainActor var availableTools: [AIToolDefinition] { selectedTools(for: currentConnection?.toolRecipient).map(\.definition) }

    func configureTools(preferences: AIInteractionPreferences,
                        mcp: AIMCPReadCatalog? = nil,
                        discovery: (@MainActor ([AIToolRegistration]) -> AIToolRegistration)? = nil, source: @escaping @MainActor () -> [AIToolRegistration]) {
        toolSource = { recipient in source() + (mcp?.registrations(for: recipient) ?? []) }
        toolDiscovery = discovery
        toolEnabled = { [weak preferences] in preferences?.toolsEnabled == true }
        toolChanges = preferences.$toolsEnabled.dropFirst().sink { [weak self] enabled in
            if !enabled { self?.stop() }
        }
    }
    @Published var textScale: Double = 1
    @Published private(set) var quickModelIsAutomatic = true
    let revealMessage = PassthroughSubject<UUID, Never>()
    private var revealedMessage: UUID?
    @Published private(set) var running = false
    @Published private(set) var status = ""
    @Published private(set) var projects: [AIChatProject] = []
    @Published private(set) var currentProjectID: UUID?
    @Published private(set) var projectError = ""
    var currentProject: AIChatProject? { projects.first { $0.id == currentProjectID } }
    @Published private(set) var agents: [AIAgentProfile] = []
    @Published private(set) var currentAgentID: UUID?
    private let agentLibrary: AIAgentLibrary?
    var agentLibraryError: String? { agentLibrary?.loadError?.localizedDescription }
    var currentAgent: AIAgentProfile? { agents.first { $0.id == currentAgentID } }
    var canSelectAgent: Bool { !running && !loadingChat && !composer.loadingFiles && turns.isEmpty }
    var agentIssue: String? {
        guard currentAgentID != nil else { return nil }
        guard currentAgent != nil else { return "这个对话的角色已不可用。请新建对话继续。" }
        if currentConnection == nil { return "角色的模型连接不可用。请核对模型或新建对话。" }
        return nil
    }

    @discardableResult
    func selectAgent(_ id: UUID?) -> Bool {
        guard canSelectAgent, id == nil || agents.contains(where: { $0.id == id }) else { return false }
        guard currentAgentID != id else { return true }
        currentAgentID = id
        conversationModel = nil
        quickModelIsAutomatic = id == nil
        return true
    }

    func saveAgent(_ draft: AIAgentProfile) throws {
        guard let agentLibrary else { throw AIAgentLibrary.Failure.unreadable }
        let old = currentAgent
        try agentLibrary.save(draft)
        if let old, agentLibrary.profiles.first(where: { $0.id == old.id }) != old { stop() }
        agents = agentLibrary.profiles
    }

    func removeAgent(_ id: UUID) throws {
        guard let agentLibrary else { throw AIAgentLibrary.Failure.unreadable }
        try agentLibrary.remove(id)
        if currentAgentID == id {
            stop()
            if turns.isEmpty { _ = selectAgent(nil) }
        }
        agents = agentLibrary.profiles
    }

    @MainActor func agentToolDefinitions() -> [AIToolDefinition] {
        var names = Set<String>()
        return toolSource(nil).map(\.definition).filter { names.insert($0.name).inserted }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    var effectiveInstructions: String? { composedInstructions(override: nil) }

    private func composedInstructions(override: String?) -> String? {
        let parts = [currentAgent?.instructions ?? "", currentProject?.instructions ?? "", chatInstructions]
        let base = override.map { [currentAgent?.instructions ?? "", $0] } ?? parts
        let nonempty = base.filter { !$0.isEmpty }
        return nonempty.isEmpty ? nil : nonempty.joined(separator: "\n\n")
    }
    @Published private(set) var chats: [AIChatSummary] = []
    @Published private(set) var chatID: UUID?
    @Published private(set) var loadingChat = false
    @Published private(set) var historyError = ""
    @Published private(set) var chatTitle = ""
    @Published var chatInstructions = "" {
        didSet { if chatInstructions != oldValue && !restoringChat { scheduleChatSave() } }
    }
    /// Emitted after successfully restoring history, independently of first-send ID allocation.
    let historyOpened = PassthroughSubject<UUID, Never>()
    /// A controller reset invalidates the whole draft, including asynchronous context work.
    let chatReset = PassthroughSubject<Void, Never>()
    private var historyRevision = UUID()
    @Published private var conversationModel: AIChatRecord.ModelReference?
    private var restoringChat = false
    private let history: AIConversationRepository?
    private let configuration: AIConfiguration
    private let runtime: AIRuntime
    private let preferredQuickModel: (() -> UUID?)?
    private let validateVisualInput: ([AIMessage], AIConnection) throws -> Void
    private let readKey: @Sendable (AIConnection) throws -> String?
    private var configurationChanges: AnyCancellable?
    private var task: AIRunHandle?
    private var pendingSave: Task<Void, Never>?
    private var activeID: UUID?
    // HTTP tool output is provisional until its final authorization check.
    private var provisionalToolTurnID: UUID?
    enum Presentation { case quick, chat }
    @Published private(set) var presentation = Presentation.quick
    var isInChat: Bool { presentation == .chat }

    init(configuration: AIConfiguration, runtime: AIRuntime, history: AIConversationRepository? = nil, agentLibrary: AIAgentLibrary? = nil,
         observesDefaultConnection: Bool = true, preferredQuickModel: (() -> UUID?)? = nil,
         validateVisualInput: @escaping ([AIMessage], AIConnection) throws -> Void = { try AIVisualInputPolicy.validate($0, connection: $1) },
         readKey: @escaping @Sendable (AIConnection) throws -> String? = { try AIConfiguration.key(for: $0) }) {
        self.configuration = configuration
        self.runtime = runtime
        self.history = history
        self.agentLibrary = agentLibrary
        self.agents = agentLibrary?.profiles ?? []
        self.readKey = readKey
        self.validateVisualInput = validateVisualInput
        self.preferredQuickModel = preferredQuickModel
        composer.observeResourceAvailability(configuration.$state.map(\.enabled).removeDuplicates().eraseToAnyPublisher())
        refreshProjects()
        refreshHistory(restoreLatest: false)
        guard observesDefaultConnection else { return }
        configurationChanges = configuration.$state.dropFirst()
            .sink { [weak self] next in
                guard let self else { return }
                let current = self.connection(in: self.configuration.state)
                let updated = self.connection(in: next)
                let oldDefault = self.configuration.state.connection(for: .quick)
                let newDefault = next.connection(for: .quick)
                let changedAutomaticDefault = !self.isInChat && self.quickModelIsAutomatic &&
                    (oldDefault.map(AIChatRecord.ModelReference.init) != newDefault.map(AIChatRecord.ModelReference.init)
                     || oldDefault?.mode != newDefault?.mode)
                guard changedAutomaticDefault || current.map(AIChatRecord.ModelReference.init) != updated.map(AIChatRecord.ModelReference.init)
                    || current?.mode != updated?.mode else { return }
                if self.isInChat { self.stop() }
                else if self.currentAgentID != nil { self.stop() }
                else { self.reset() }
            }
    }

    enum ViewScope { case sidebar, conversation, settings }

    func viewUpdates(_ scope: ViewScope) -> [AnyPublisher<Void, Never>] {
        func changes<P: Publisher>(_ source: P) -> AnyPublisher<Void, Never> where P.Output: Equatable, P.Failure == Never {
            source.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher()
        }
        switch scope {
        case .conversation: return [objectWillChange.eraseToAnyPublisher()]
        case .sidebar:
            return [changes($chats), changes($projects), changes($chatID), changes($currentProjectID), changes($historyError), changes($loadingChat)]
        case .settings:
            return [changes($conversationModel), changes($chatTitle), changes($chatInstructions), changes($projects),
                    changes($currentProjectID), changes($loadingChat), changes($running)]
        }
    }

    var canSendDraft: Bool {
        !running && !loadingChat && !composer.loadingFiles && matchesCurrentModel && currentConnection != nil && visualInputIssue == nil &&
        (!composer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !composer.attachments.isEmpty)
    }

    var visualInputIssue: String? {
        guard let connection = currentConnection, !AIVisualInputPolicy.supports(connection) else { return nil }
        let attachments = composer.attachments
        let question = submissionQuestion(composer.text, attachments: attachments)
        let outgoing = messages(for: AIConversationAttachment.requestText(question: question, attachments: attachments),
                                images: attachments.compactMap(\.image), sources: attachments.compactMap(\.visualSource))
        return outgoing.contains { !$0.images.isEmpty } ? AIResponseError.visionUnavailable.localizedDescription : nil
    }

    /// The attachment follows this live session, including its explicit model selection.
    var canAttachModuleContext: Bool { currentConnection != nil && !loadingChat && !composer.loadingFiles }

    var lastAnswer: String? { turns.last(where: { !$0.answer.isEmpty })?.answer }
    var currentConnection: AIConnection? { connection(in: configuration.state) }

    private func connection(in state: AIConfiguration.State) -> AIConnection? {
        guard state.enabled else { return nil }
        if currentAgentID != nil, currentAgent == nil { return nil }
        if let reference = conversationModel ?? currentAgent?.defaultModel {
            return resolveModel(reference, in: state)
        }
        if !isInChat, let id = preferredQuickModel?(),
           let connection = state.connections.first(where: { $0.id == id && $0.isConfigured && $0.taskKind == .text }) { return connection }
        return state.connection(for: isInChat ? .chat : .quick)
    }

    private func resolveModel(_ reference: AIChatRecord.ModelReference, in state: AIConfiguration.State) -> AIConnection? {
        state.connections.first {
            $0.id == reference.profileID && $0.isConfigured && $0.taskKind == .text && AIChatRecord.ModelReference($0) == reference
        }
    }

    var matchesCurrentModel: Bool {
        guard let conversationModel else { return true }
        return currentConnection.map(AIChatRecord.ModelReference.init) == conversationModel
    }

    /// A nonempty entry is a submission, not a composer prefill. Keep it only if rejected.
    func consumeEntry(_ input: String) -> String? {
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return submit(input) ? "" : input
    }

    @discardableResult
    func submit(_ input: String, instructions: String? = nil, connection override: AIConnection? = nil, attachments suppliedAttachments: [AIConversationAttachment]? = nil) -> Bool {
        submit(input, instructions: instructions, connection: override, attachments: suppliedAttachments, branchPrefix: nil)
    }

    /// Validate the complete outbound request before committing a retry branch.
    private func submit(_ input: String, instructions: String?, connection override: AIConnection?,
                        attachments suppliedAttachments: [AIConversationAttachment]?, branchPrefix: [Turn]?) -> Bool {
        guard agentIssue == nil else { status = agentIssue ?? ""; return false }
        guard !running, !loadingChat, !composer.loadingFiles, configuration.state.enabled,
              !isInChat || override == nil || branchPrefix != nil,
              let connection = override ?? currentConnection, connection.isConfigured, connection.taskKind == .text,
              configuration.state.connections.contains(connection),
              branchPrefix != nil || conversationModel == nil || conversationModel == AIChatRecord.ModelReference(connection) else { return false }
        let attachments = suppliedAttachments ?? composer.attachments
        let question = submissionQuestion(input, attachments: attachments)
        guard !question.isEmpty else { return false }
        let maximumQuestionBytes = 32_000
        let requestText = AIConversationAttachment.requestText(question: question, attachments: attachments)
        guard requestText.utf8.count <= maximumQuestionBytes else {
            status = "问题太长，请缩短后重试。"
            return false
        }

        let baseInstructions = composedInstructions(override: instructions)
        guard validateInstructions(baseInstructions) else { return false }
        let toolCatalog: [AIToolRegistration]
        let system: String?
        do {
            // This UI model is called on the main actor. Freeze metadata before
            // draft mutation; provider leases are still acquired only at dispatch.
            (toolCatalog, system) = try MainActor.assumeIsolated {
                let catalog = try requestToolCatalog(supportsTools: connection.supportsTools, recipient: connection.toolRecipient)
                let sections = catalog.compactMap { tool -> AIInstructionSection? in
                    guard let owner = tool.owner, let definition = tool.moduleInstructions else { return nil }
                    return .init(moduleID: owner, definition: definition)
                }
                return (catalog, try AIInstructionSection.compose(base: baseInstructions, sections: sections))
            }
        } catch { status = error.localizedDescription; return false }
        guard AIConversationAttachment.fits(attachments) else { status = AIResponseError.requestTooLarge.localizedDescription; return false }
        let requestMessages = messages(for: requestText, instructions: system,
                                       images: attachments.compactMap(\.image), sources: attachments.compactMap(\.visualSource), history: branchPrefix)
        do { try validateVisualInput(requestMessages, connection) }
        catch { status = error.localizedDescription; return false }
        if let branchPrefix { startBranch(with: branchPrefix) }
        let turn = Turn(question: question, attachments: attachments.isEmpty ? nil : attachments, progress: .init())
        composer.clear()
        revealedMessage = nil
        conversationModel = AIChatRecord.ModelReference(connection)
        turns.append(turn)
        if chatTitle.isEmpty {
            chatTitle = String(question.split(whereSeparator: \.isNewline).first?.prefix(72) ?? "")
        }
        activeID = turn.id
        provisionalToolTurnID = !toolCatalog.isEmpty && !connection.protocolKind.isSubscription ? turn.id : nil
        running = true
        status = ""
        saveChat()
        task = AIRunHandle.start(runtime: runtime, connection: connection, readKey: readKey, messages: requestMessages,
            prepareTools: { [weak self] in
                guard let self else { return nil }
                guard self.toolEnabled() || toolCatalog.isEmpty,
                      toolCatalog.allSatisfy({ $0.available() }) else { throw AIActionError.unavailable }
                let registrations = toolCatalog.map { $0.forRun() }
                guard registrations.allSatisfy({ $0.available() }) else { throw AIActionError.unavailable }
                guard !registrations.isEmpty else { return nil }
                return try AIToolRun(registrations: registrations, recipient: connection.toolRecipient, isCurrent: { [weak self] in
                    guard let self else { return false }
                    return self.activeID == turn.id && self.toolEnabled() && self.configuration.state.enabled &&
                        self.currentConnection == connection && registrations.allSatisfy({ $0.available() })
                }, approveRequest: { [weak self] context in
                    guard let self else { return false }
                    return await self.toolApproval.request(context)
                })
            }, progress: { [weak self] event in
                guard let self, self.activeID == turn.id, let index = self.turns.indices.last else { return }
                self.turns[index].progress?.apply(event)
            }, text: { [weak self] delta in
                guard let self, self.activeID == turn.id, let index = self.turns.indices.last else { return }
                self.turns[index].progress?.apply(.writing); self.turns[index].answer += delta
            }, completion: { [weak self] result in
                guard let self, self.activeID == turn.id, let index = self.turns.indices.last else { return }
                switch result {
                case .success:
                    self.turns[index].progress?.apply(.completed); self.turns[index].complete = true
                    self.finish()
                    if self.isInChat { self.configuration.recordChatModel(connection.id) }
                case .failure(let error):
                    if error is AIToolHTTPTransport.AuthorizationExpired {
                        self.turns[index].answer = ""
                        self.turns[index].progress = .init()
                    }
                    self.turns[index].progress?.apply(.failed); self.finish(); self.status = error.localizedDescription
                }
                self.saveChat()
            })
        return true
    }

    private func submissionQuestion(_ input: String, attachments: [AIConversationAttachment]) -> String {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty && !attachments.isEmpty ? "请分析所附内容。" : raw
    }

    func messages(for question: String, instructions: String? = nil, images: [AIImageInput] = [], sources: [AIVisualSource] = [], history sourceTurns: [Turn]? = nil) -> [AIMessage] {
        var history = [AIMessage]()
        var remaining = 64_000 - question.utf8.count
        var imageBytes = AIImageInput.maximumRequestBytes - images.reduce(0, { $0 + $1.data.count })
        var imageCount = 5 - images.count
        for previous in (sourceTurns ?? turns).reversed() where previous.complete {
            let size = previous.requestText.utf8.count + previous.answer.utf8.count
            let previousImages = (previous.attachments ?? []).compactMap(\.image)
            let previousBytes = previousImages.reduce(0, { $0 + $1.data.count })
            guard size <= remaining, previousImages.count <= imageCount, previousBytes <= imageBytes else { break }
            imageBytes -= previousBytes; imageCount -= previousImages.count
            history.append(AIMessage(role: .assistant, content: previous.answer))
            history.append(AIMessage(role: .user, content: previous.requestText, images: previousImages, visualSources: (previous.attachments ?? []).compactMap(\.visualSource)))
            remaining -= size
        }
        var messages = instructions.map { [AIMessage(role: .system, content: $0)] } ?? []
        messages.append(contentsOf: history.reversed())
        messages.append(AIMessage(role: .user, content: question, images: images, visualSources: sources))
        return messages
    }

    func stop() {
        guard running else { return }
        task?.cancel()
        if let index = turns.indices.last {
            if turns[index].id == provisionalToolTurnID {
                turns[index].answer = ""
                turns[index].progress = .init()
            }
            turns[index].progress?.apply(.cancelled)
        }
        finish()
        status = "已停止。"
        saveChat()
    }

    func beginChat(restoreLatest: Bool = false) {
        guard !isInChat else { return }
        presentation = .chat
        refreshProjects()
        if !turns.isEmpty {
            if chatTitle.isEmpty { chatTitle = String(turns[0].question.split(whereSeparator: \.isNewline).first?.prefix(72) ?? "") }
            if turns.contains(where: \.complete), let connection = currentConnection {
                configuration.recordChatModel(connection.id)
            }
            saveChat()
        }
        else { refreshHistory(restoreLatest: restoreLatest && currentAgentID == nil) }
    }

    func openChat(_ id: UUID) {
        guard let history else { return }
        if chatID == id {
            historyRevision = UUID()
            loadingChat = false
            return
        }
        stop()
        saveChat()
        let revision = UUID()
        historyRevision = revision
        loadingChat = true
        history.perform({ store in (try store.load(id), try store.list(), try store.projects()) }) { [weak self] result in
            guard let self, self.historyRevision == revision else { return }
            self.loadingChat = false
            switch result {
            case .success(let (record?, summaries, projects)):
                self.projects = projects
                self.applyHistory(.success(summaries))
                self.restoringChat = true
                defer { self.restoringChat = false }
                self.currentProjectID = self.chats.first { $0.id == record.id }?.projectID
                self.chatTitle = self.chats.first { $0.id == record.id }?.title ?? ""
                self.chatID = record.id
                self.currentAgentID = record.content.agentID
                self.conversationModel = record.content.model
                self.turns = record.content.turns.map { stored in
                    var turn = stored
                    if var trace = turn.progress, trace.active {
                        trace.apply(turn.complete ? .completed : .cancelled)
                        turn.progress = trace
                    }
                    return turn
                }
                self.composer.clear()
                self.revealedMessage = nil
                self.quickModelIsAutomatic = false
                self.chatInstructions = record.content.instructions ?? ""
                self.status = ""
                self.historyError = ""
                self.historyOpened.send(record.id)
            case .success, .failure:
                self.historyError = "无法读取这段对话。"
            }
        }
    }

    func deleteChat(_ id: UUID) {
        guard let history else { return }
        if chatID == id { reset() }
        else if loadingChat {
            historyRevision = UUID()
            loadingChat = false
        }
        history.perform({ store in try store.remove(id); return try store.list() }) { [weak self] result in
            self?.applyHistory(result)
        }
    }

    func updateChat(_ id: UUID, change: AIConversationRepository.Change) {
        guard let history else { return }
        if id == chatID, case .rename(let title) = change {
            chatTitle = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        }
        history.perform({ store in try store.update(id, change: change); return try store.list() }) { [weak self] result in
            guard let self else { return }
            self.applyHistory(result)
            // An incoming load may have captured metadata before this edit.
            if case .rename = change, case .success(let rows) = result,
               self.chatID == id, let row = rows.first(where: { $0.id == id }) {
                self.chatTitle = row.title
            }
            // A load queued before the move can restore the source's old group.
            if case .project = change, case .success(let rows) = result,
               self.chatID == id,
               let row = rows.first(where: { $0.id == id }), self.currentProjectID != row.projectID {
                self.currentProjectID = row.projectID
                self.stop()
                self.saveChat()
            }
        }
    }

    func duplicateChat(_ id: UUID) {
        guard let history else { return }
        // Queue the displayed snapshot before the copy, including partial output
        // and instruction edits still inside the save debounce.
        if id == chatID { saveChat() }
        let revision = historyRevision
        history.perform({ try $0.duplicate(id) }) { [weak self] result in
            guard let self, self.historyRevision == revision else { return }
            if case .success(let id?) = result { self.openChat(id) }
            else { self.historyError = "无法创建对话分支。" }
        }
    }

    func transcript(_ id: UUID, completion: @escaping (String?) -> Void) {
        if id == chatID {
            completion(Self.transcript(turns))
            return
        }
        guard let history else { completion(nil); return }
        history.perform({ try $0.load(id) }) { result in
            guard case .success(let record?) = result else { completion(nil); return }
            completion(Self.transcript(record.content.turns))
        }
    }

    private static func transcript(_ turns: [Turn]) -> String {
        turns.map { "## 用户\n\n" + $0.requestText + "\n\n## 助手\n\n" + $0.answer }.joined(separator: "\n\n")
    }

    enum ModelChange { case emptyOnly, forkContinuation }

    @discardableResult
    func chooseModel(_ id: UUID, behavior: ModelChange = .emptyOnly, automatic: Bool = false) -> Bool {
        guard !running, !loadingChat, !composer.loadingFiles, configuration.state.enabled,
              (currentAgentID == nil || currentAgent != nil), !(automatic && currentAgentID != nil),
              let connection = configuration.state.connections.first(where: { $0.id == id && $0.isConfigured && $0.taskKind == .text }) else { return false }
        if !turns.isEmpty {
            guard behavior == .forkContinuation, matchesCurrentModel, currentConnection != nil else { return false }
            if currentConnection?.id != id { startBranch(with: turns) }
        }
        conversationModel = AIChatRecord.ModelReference(connection)
        quickModelIsAutomatic = automatic
        saveChat()
        return true
    }

    /// Edits and retries create a new conversation so later messages and the
    /// original answer remain available in history. All forks retain the exact
    /// model/account reference; they cannot bypass unavailable-model checks.
    @discardableResult
    func resubmit(_ turnID: UUID, question: String? = nil, modelID: UUID? = nil) -> Bool {
        guard canRevise, let index = turns.firstIndex(where: { $0.id == turnID }) else { return false }
        let input = (question ?? turns[index].question).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, input.utf8.count <= 32_000 else { return false }
        let attachments = turns[index].attachments ?? []
        guard AIConversationAttachment.requestText(question: input, attachments: attachments).utf8.count <= 32_000 else { return false }
        guard validateInstructions(effectiveInstructions) else { return false }
        let nextModel: AIConnection?
        if let modelID {
            guard let candidate = configuration.state.connections.first(where: { $0.id == modelID && $0.isConfigured && $0.taskKind == .text }) else { return false }
            nextModel = candidate
        } else { nextModel = nil }
        let draft = composer.snapshot
        let accepted = submit(input, instructions: nil, connection: nextModel, attachments: attachments,
                              branchPrefix: Array(turns.prefix(index)))
        if accepted { composer.restore(draft) }
        return accepted
    }

    @discardableResult
    func branch(after turnID: UUID) -> Bool {
        guard canRevise, let index = turns.firstIndex(where: { $0.id == turnID }), turns[index].complete else { return false }
        startBranch(with: Array(turns.prefix(index + 1)))
        saveChat()
        return true
    }

    var canRevise: Bool {
        !running && !loadingChat && !composer.loadingFiles && matchesCurrentModel && currentConnection != nil
    }

    func renameCurrentChat(_ title: String) {
        guard !loadingChat else { return }
        chatTitle = String(title.prefix(120))
        scheduleChatSave()
    }

    private func validateInstructions(_ instructions: String?) -> Bool {
        guard (instructions?.utf8.count ?? 0) <= 32_000 else {
            status = "角色、项目与会话指令合计过长，请缩短后重试。"
            return false
        }
        return true
    }

    private func startBranch(with prefix: [Turn]) {
        saveChat()
        historyRevision = UUID()
        let sourceTitle = chatTitle.isEmpty ? String(turns.first?.question.prefix(72) ?? "") : chatTitle
        chatID = nil
        chatTitle = String((sourceTitle + " · 分支").prefix(120))
        turns = prefix
        status = ""
    }

    func setProject(_ id: UUID?) {
        guard !loadingChat, id == nil || projects.contains(where: { $0.id == id }) else { return }
        if currentProjectID == id { return }
        stop()
        currentProjectID = id
        saveChat()
    }

    func moveChat(_ id: UUID, to projectID: UUID?) {
        guard projectID == nil || projects.contains(where: { $0.id == projectID }) else { return }
        if id == chatID { setProject(projectID) }
        else { updateChat(id, change: .project(projectID)) }
    }

    func saveProject(_ project: AIChatProject, completion: @escaping (Bool) -> Void) {
        guard let history else { completion(false); return }
        if currentProjectID == project.id, currentProject != project { stop() }
        history.perform({ store in try store.saveProject(project); return try store.projects() }) { [weak self] result in
            guard let self else { completion(false); return }
            switch result {
            case .success(let projects): self.projects = projects; self.projectError = ""; completion(true)
            case .failure: self.projectError = "无法保存项目。"; completion(false)
            }
        }
    }

    func removeProject(_ id: UUID) {
        guard let history else { return }
        if currentProjectID == id { setProject(nil) }
        history.perform({ store in try store.removeProject(id); return (try store.projects(), try store.list()) }) { [weak self] result in
            guard let self else { return }
            if case .success(let (projects, chats)) = result {
                self.projects = projects
                self.chats = chats
                self.projectError = ""
                // A queued open may have restored the removed group after the
                // initial check. Reconcile before stopping/saving any response.
                if self.currentProjectID == id {
                    self.currentProjectID = nil
                    self.stop()
                    self.saveChat()
                }
            } else { self.projectError = "无法移除项目。" }
        }
    }

    private func refreshProjects() {
        history?.perform({ try $0.projects() }) { [weak self] result in
            guard let self else { return }
            if case .success(let projects) = result { self.projects = projects }
            else { self.projectError = "无法读取项目。" }
        }
    }

    private var launcherPreservation: (id: UUID, isCurrent: () -> Bool)?
    private var launcherPreservationChanges: AnyCancellable?

    /// A navigation arms a one-shot lease for the real, possibly deferred page-leave callback.
    /// Failed/no-op commands and a subsequent route change cannot preserve an unrelated leave.
    @discardableResult
    func navigatePreservingLauncherConversation(currentPage: @escaping () -> PageID?,
                                                 changes: AnyPublisher<PageID, Never>,
                                                 _ navigate: () -> Bool) -> Bool {
        cancelLauncherPreservation()
        guard !isInChat, let origin = currentPage() else { return navigate() }
        let id = UUID()
        // Also support a host which dispatches leave synchronously after changing its route.
        launcherPreservation = (id, { currentPage().map { $0 != origin } ?? false })
        let admitted = navigate()
        guard launcherPreservation?.id == id else { return admitted }
        guard admitted, let destination = currentPage(), destination != origin else {
            cancelLauncherPreservation()
            return admitted
        }
        launcherPreservation = (id, { currentPage() == destination })
        launcherPreservationChanges = changes.sink { [weak self] next in
            precondition(Thread.isMainThread)
            if next != destination { self?.cancelLauncherPreservation() }
        }
        return admitted
    }

    private func cancelLauncherPreservation() {
        launcherPreservation = nil
        launcherPreservationChanges?.cancel()
        launcherPreservationChanges = nil
    }

    func leaveLauncher(allowPreservation: Bool = true) {
        let preserve = allowPreservation && launcherPreservation?.isCurrent() == true
        cancelLauncherPreservation()
        if !isInChat && !preserve { reset() }
    }

    func closeChat() {
        reset()
        presentation = .quick
        // Catalogs belong to the shared session, not the lifetime of the window.
        historyError = ""
    }

    func reset(projectID: UUID? = nil) {
        cancelLauncherPreservation()
        stop()
        saveChat()
        historyRevision = UUID()
        loadingChat = false
        chatID = nil
        currentProjectID = projectID.flatMap { id in projects.contains { $0.id == id } ? id : nil }
        conversationModel = nil
        currentAgentID = nil
        turns = []
        chatTitle = ""
        restoringChat = true
        chatInstructions = ""
        restoringChat = false
        status = ""
        composer.clear()
        revealedMessage = nil
        quickModelIsAutomatic = true
        chatReset.send()
    }

    private func scheduleChatSave() {
        pendingSave?.cancel()
        pendingSave = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 350_000_000) }
            catch { return }
            self?.saveChat()
        }
    }

    private func saveChat() {
        pendingSave?.cancel()
        pendingSave = nil
        guard let history, let conversationModel, !turns.isEmpty else { return }
        let id = chatID ?? UUID()
        chatID = id
        var storedTurns = turns
        if let provisionalToolTurnID, let index = storedTurns.lastIndex(where: { $0.id == provisionalToolTurnID }) {
            storedTurns[index].answer = ""
            storedTurns[index].progress = nil
        }
        let record = AIChatRecord(id: id, content: .init(model: conversationModel, turns: storedTurns,
                                                        instructions: chatInstructions.isEmpty ? nil : chatInstructions,
                                                        agentID: currentAgentID))
        let title = chatTitle
        let projectID = currentProjectID
        history.perform({ store in
            try store.save(record, title: title, projectID: projectID)
            return try store.list()
        }) { [weak self] result in
            self?.applyHistory(result)
        }
    }

    private func refreshHistory(restoreLatest: Bool) {
        guard let history else { return }
        let revision = historyRevision
        loadingChat = restoreLatest
        history.perform({ try $0.list() }) { [weak self] result in
            guard let self else { return }
            self.applyHistory(result)
            guard self.historyRevision == revision else { return }
            self.loadingChat = false
            if restoreLatest, let latest = self.chats.first(where: { !$0.archived }) { self.openChat(latest.id) }
        }
    }

    private func applyHistory(_ result: Result<[AIChatSummary], Error>) {
        switch result {
        case .success(let summaries): chats = summaries; historyError = ""
        case .failure: historyError = "无法更新本地对话历史。"
        }
    }

    private func finish() {
        toolApproval.cancel()
        activeID = nil
        provisionalToolTurnID = nil
        task = nil
        running = false
    }
}

extension AIConversationSession {
    var conversationTitle: String {
        let title = chats.first(where: { $0.id == chatID })?.title ?? turns.first?.question ?? "新对话"
        return String(title.split(separator: "\n").first.map(String.init)?.prefix(60) ?? "新对话")
    }
    var canRegenerate: Bool { canRevise && !turns.isEmpty }

    @discardableResult
    func regenerate(modelID: UUID? = nil) -> Bool {
        guard canRegenerate, let last = turns.last else { return false }
        return resubmit(last.id, modelID: modelID)
    }

    func neighboringChat(_ direction: Int) -> UUID? {
        let ids = chats.filter { !$0.archived }.sorted { $0.updated < $1.updated }.map(\.id)
        guard !ids.isEmpty else { return nil }
        guard let chatID, let index = ids.firstIndex(of: chatID) else { return direction < 0 ? ids.last : nil }
        let next = index + (direction < 0 ? -1 : 1)
        return ids.indices.contains(next) ? ids[next] : nil
    }

    func navigateChat(_ direction: Int) {
        guard !running, let id = neighboringChat(direction) else { return }
        openChat(id)
    }

    func previousMessage() {
        guard !turns.isEmpty else { return }
        let index = revealedMessage.flatMap { id in turns.firstIndex { $0.id == id } } ?? turns.count
        let target = turns[max(0, index - 1)].id
        revealedMessage = target
        revealMessage.send(target)
    }

}

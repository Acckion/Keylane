import Combine
import Foundation
import KeylaneCore

/// Builds an explicit registration for a reviewed offer. No extension store
/// or conversation discovers these registrations automatically.
enum AIReviewedExtensionTool {
    @MainActor static func installedRegistrations(
        _ installations: [RaycastStoreInstallation], backend: RaycastStoreInstallCoordinator,
        configuration: AIConfiguration, runtime: AIRuntime,
        visible: @escaping @MainActor @Sendable (RaycastStoreInstallation, RaycastStoreInstallation.Tool) -> Bool
    ) -> [AIToolRegistration] {
        installations.sorted { $0.source.slug < $1.source.slug }.flatMap { installation in
            guard installation.enabled, !installation.pendingOperation else { return [AIToolRegistration]() }
            return installation.tools.compactMap { tool in
                guard tool.authorization != nil, visible(installation, tool) else { return nil }
                return registration(installation: installation, tool: tool, backend: backend, configuration: configuration, runtime: runtime) {
                    visible(installation, tool)
                }
            }
        }
    }

    static func registration(offer: MacOSReviewedExtensionAITools.Offer,
                             registry: MacOSReviewedExtensionAITools) -> AIToolRegistration {
        registration(definition: offer.definition, sourceTitle: nil, current: { await registry.isCurrent(offer) }) { call in
            try await registry.invoke(offer, call: call) { candidate in
                candidate.offer.entry == offer.entry && candidate.call == call
            }
        }
    }

    static func registration(installation: RaycastStoreInstallation, tool: RaycastStoreInstallation.Tool,
                             backend: RaycastStoreInstallCoordinator, configuration: AIConfiguration, runtime: AIRuntime,
                             available: @escaping @MainActor @Sendable () -> Bool) -> AIToolRegistration {
        let current: @Sendable () async -> Bool = { await backend.isToolCurrent(installation, tool: tool) }
        if tool.requiresReviewedAI {
            return registration(definition: tool.definition, sourceTitle: installation.manifest.title,
                                available: available, current: current,
                                prepareModel: { call, recipient in
                guard let route = ToolRoute(configuration: configuration, expected: recipient),
                      await current(), available(), route.live else { throw AIToolContractError.unavailable }
                let prompt = try await backend.prepareToolAI(installation, tool: tool, call: call)
                try Task.checkCancellation()
                guard route.live, available(), await current() else { throw AIToolContractError.unavailable }
                let perform: @MainActor @Sendable () async throws -> AIToolResult = {
                    guard route.claim(), available(), await current() else { throw AIToolContractError.unavailable }
                    return try await backend.runTool(installation, tool: tool, call: call, approvedPrompt: prompt) { @MainActor in
                        guard route.live, available(), await current() else { throw CancellationError() }
                        let identity = StoreRuntimeBridge.Installation(id: installation.id.uuidString, generation: installation.generation)
                        let bridge = MacOSReviewedAIAsk(recipient: route.recipient, approve: { request in
                            // The native approval for this prepared operation has
                            // already displayed the exact prompt and recipient.
                            guard route.live, available(), request.prompt == prompt,
                                  request.recipient == route.recipient, request.installation == identity else { return false }
                            return await current()
                        }, provideApproved: { approval in
                            guard route.live, available(), await current() else { throw CancellationError() }
                            return try await runtime.generateReviewedExtensionText(approval: approval, selected: route.connection,
                                readKey: { try AIConfiguration.key(for: $0) })
                        })
                        route.onRetire = { [weak bridge] in bridge?.revoke() }
                        defer { route.onRetire = nil; bridge.revoke() }
                        let answer = try await bridge.ask(prompt, commandID: tool.definition.name, installation: identity,
                                                          isCurrent: { true }, isVisible: { route.live && available() })
                        try Task.checkCancellation()
                        guard route.live, available(), await current() else { throw CancellationError() }
                        return answer.text
                    }
                }
                return ModelInvocation(prompt: prompt, routeIsCurrent: { await route.live }, perform: perform)
            }) { _ in throw AIToolContractError.unavailable }
        }
        return registration(definition: tool.definition, sourceTitle: installation.manifest.title, available: available,
                            current: current, confirm: { call in
            guard tool.hasConfirmation else { return nil }
            return try await backend.toolConfirmation(installation, tool: tool, call: call)
        }) { call in
            try await backend.runTool(installation, tool: tool, call: call)
        }
    }

    private struct ModelInvocation: Sendable {
        let prompt: String
        let routeIsCurrent: @Sendable () async -> Bool
        let perform: @MainActor @Sendable () async throws -> AIToolResult
    }

    @MainActor private final class ToolRoute {
        let connection: AIConnection
        let recipient: MacOSReviewedAIAsk.Recipient
        private(set) var live = true
        var onRetire: (() -> Void)?
        private var used = false
        private var observation: AnyCancellable?

        init?(configuration: AIConfiguration, expected: AIToolRecipient) {
            guard configuration.state.enabled else { return nil }
            func matches(_ state: AIConfiguration.State) -> [AIConnection] {
                state.connections.filter { $0.completionURL?.absoluteString == expected.destination && $0.model == expected.model }
            }
            let candidates = matches(configuration.state)
            guard candidates.count == 1, let candidate = candidates.first,
                  AIReviewedExtensionRequest.isSelectable(candidate), let endpoint = candidate.completionURL,
                  let recipient = MacOSReviewedAIAsk.Recipient(endpoint: endpoint, model: candidate.model) else { return nil }
            self.connection = candidate
            self.recipient = recipient
            observation = configuration.$state.sink { [weak self] state in
                guard let self, self.live, !state.enabled || matches(state) != [candidate] else { return }
                self.live = false
                self.onRetire?()
            }
        }

        func claim() -> Bool {
            guard live, !used else { return false }
            used = true
            return true
        }
    }

    private static func registration(definition: AIToolDefinition, sourceTitle: String?,
                                     available: @escaping @MainActor @Sendable () -> Bool = { true },
                                     current: @escaping @Sendable () async -> Bool,
                                     confirm: @escaping @MainActor @Sendable (AIToolCall) async throws -> String? = { _ in nil },
                                     prepareModel: (@MainActor @Sendable (AIToolCall, AIToolRecipient) async throws -> ModelInvocation)? = nil,
                                     execute: @escaping @MainActor @Sendable (AIToolCall) async throws -> AIToolResult)
        -> AIToolRegistration {
        let impact = AIActionImpact([.computation, .modelDisclosure])
        var registration = AIToolRegistration(definition: definition, impact: impact, available: available) { _ in
            throw AIToolContractError.unavailable
        }
        registration.concludesToolUseOnSuccess = true
        registration.successProgressMessage = "扩展工具已返回结果。本轮工具已关闭。"
        registration.verifyAdvertisement = current
        registration.prepare = { call, recipient in
            guard let recipient, !recipient.destination.isEmpty, !recipient.model.isEmpty,
                  await current() else { throw AIToolContractError.unavailable }
            let arguments = try AIToolWire.string(call.arguments)
            let source = sourceTitle.map { "来源扩展：\($0)\n" } ?? ""
            let advisory = try await confirm(call)
            let model = try await prepareModel?(call, recipient)
            try Task.checkCancellation()
            guard await current() else { throw AIToolContractError.unavailable }
            let approval = """
            \(source)扩展工具参数：\(arguments)
            直接接收方：\(recipient.destination)
            模型：\(recipient.model)
            """ + (advisory.map { "\n\n扩展提供的说明\n" + $0 } ?? "")
                + (model.map { "\n\n工具将额外发送以下内容给同一模型\n" + $0.prompt } ?? "")
            return AIToolPreparedOperation(displayArguments: "扩展工具参数需在确认时查看", approvalArguments: approval,
                resultIsCurrent: {
                    if let model, !(await model.routeIsCurrent()) { return false }
                    return await current()
                }, impact: impact, perform: {
                    // AIToolRun invokes the prepared operation only after this
                    // recipient's native confirmation succeeds.
                    guard await current() else { throw AIToolContractError.unavailable }
                    if let model { return try await model.perform() }
                    return try await execute(call)
                })
        }
        return registration
    }
}

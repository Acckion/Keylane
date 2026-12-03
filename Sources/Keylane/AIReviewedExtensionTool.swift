import Foundation
import KeylaneCore

/// Builds an explicit registration for a reviewed offer. No extension store
/// or conversation discovers these registrations automatically.
enum AIReviewedExtensionTool {
    @MainActor static func installedRegistrations(
        _ installations: [RaycastStoreInstallation], backend: RaycastStoreInstallCoordinator,
        visible: @escaping @MainActor @Sendable (RaycastStoreInstallation, RaycastStoreInstallation.Tool) -> Bool
    ) -> [AIToolRegistration] {
        installations.sorted { $0.source.slug < $1.source.slug }.flatMap { installation in
            guard installation.enabled, !installation.pendingOperation else { return [AIToolRegistration]() }
            return installation.tools.compactMap { tool in
                guard tool.authorization != nil, visible(installation, tool) else { return nil }
                return registration(installation: installation, tool: tool, backend: backend) { visible(installation, tool) }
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
                             backend: RaycastStoreInstallCoordinator,
                             available: @escaping @MainActor @Sendable () -> Bool) -> AIToolRegistration {
        registration(definition: tool.definition, sourceTitle: installation.manifest.title, available: available,
                     current: { await backend.isToolCurrent(installation, tool: tool) }, confirm: { call in
            guard tool.hasConfirmation else { return nil }
            return try await backend.toolConfirmation(installation, tool: tool, call: call)
        }) { call in
            try await backend.runTool(installation, tool: tool, call: call)
        }
    }

    private static func registration(definition: AIToolDefinition, sourceTitle: String?,
                                     available: @escaping @MainActor @Sendable () -> Bool = { true },
                                     current: @escaping @Sendable () async -> Bool,
                                     confirm: @escaping @MainActor @Sendable (AIToolCall) async throws -> String? = { _ in nil },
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
            try Task.checkCancellation()
            guard await current() else { throw AIToolContractError.unavailable }
            let approval = """
            \(source)扩展工具参数：\(arguments)
            直接接收方：\(recipient.destination)
            模型：\(recipient.model)
            """ + (advisory.map { "\n\n扩展提供的说明\n" + $0 } ?? "")
            return AIToolPreparedOperation(displayArguments: "扩展工具参数需在确认时查看", approvalArguments: approval,
                resultIsCurrent: current, impact: impact, perform: {
                    // AIToolRun invokes the prepared operation only after this
                    // recipient's native confirmation succeeds.
                    guard await current() else { throw AIToolContractError.unavailable }
                    return try await execute(call)
                })
        }
        return registration
    }
}

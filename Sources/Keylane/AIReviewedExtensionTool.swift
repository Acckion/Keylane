import Foundation
import KeylaneCore

/// Builds an explicit registration for a reviewed offer. No extension store
/// or conversation discovers these registrations automatically.
enum AIReviewedExtensionTool {
    static func registration(offer: MacOSReviewedExtensionAITools.Offer,
                             registry: MacOSReviewedExtensionAITools) -> AIToolRegistration {
        let impact = AIActionImpact([.computation, .modelDisclosure])
        var registration = AIToolRegistration(definition: offer.definition, impact: impact) { _ in
            throw AIToolContractError.unavailable
        }
        registration.concludesToolUseOnSuccess = true
        registration.successProgressMessage = "扩展工具已返回结果。本轮工具已关闭。"
        registration.prepare = { call, recipient in
            guard let recipient, !recipient.destination.isEmpty, !recipient.model.isEmpty,
                  await registry.isCurrent(offer) else { throw AIToolContractError.unavailable }
            let arguments = try AIToolWire.string(call.arguments)
            let approval = """
            扩展工具参数：\(arguments)
            直接接收方：\(recipient.destination)
            模型：\(recipient.model)
            """
            return AIToolPreparedOperation(displayArguments: "扩展工具参数需在确认时查看", approvalArguments: approval,
                resultIsCurrent: { await registry.isCurrent(offer) }, impact: impact, perform: {
                    // AIToolRun invokes the prepared operation only after this
                    // recipient's native confirmation succeeds.
                    try await registry.invoke(offer, call: call) { candidate in
                        candidate.offer.entry == offer.entry && candidate.call == call
                    }
                })
        }
        return registration
    }
}

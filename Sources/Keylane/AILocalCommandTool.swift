import Foundation
import KeylaneCore

enum AILocalCommandTool {
    static let registration = AIToolRegistration(
        definition: AILocalCommand.definition, requiresConfirmation: true,
        impact: .init([.computation, .modelDisclosure]), prepare: { call, recipient in
            guard let recipient, !recipient.destination.isEmpty, !recipient.model.isEmpty else {
                throw AIToolContractError.unavailable
            }
            let command = try AILocalCommand(call.arguments)
            return .init(
                displayArguments: command.displayCommand,
                approvalArguments: """
                命令：\(command.displayCommand)
                工作目录：\(AILocalCommand.workingDirectory)
                影响：在本机执行固定的只读命令，输出会发送给所选模型。
                直接接收方：\(recipient.destination)
                模型：\(recipient.model)
                """
            ) {
                try await command.run()
            }
        }, perform: { _ in throw AIToolContractError.unavailable })
}

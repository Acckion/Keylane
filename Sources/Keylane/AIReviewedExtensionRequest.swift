import Combine
import Foundation
import KeylaneCore
import os

/// One Launcher visit. The host must supply an explicit selection for an
/// independently reviewed command. No global AI or AI Chat default is used.
@MainActor
final class AIReviewedExtensionRequest {
    struct Selection: Sendable {
        var defaultID: UUID?
        var aliases: [String: UUID] = [:]

        static func authorized(_ grant: RaycastStoreInstallation.AIRequestAuthorization) -> Self {
            authorized(connectionID: grant.connectionID, modelSelector: grant.modelSelector)
        }

        static func authorized(connectionID: UUID, modelSelector: String?) -> Self {
            if let selector = modelSelector {
                // Selecting an explicit SDK symbol authorizes that symbol
                // only, never a different alias or the global/default model.
                return .init(aliases: [selector: connectionID])
            }
            return .init(defaultID: connectionID)
        }
    }

    private struct Routes: Equatable {
        struct Target: Equatable {
            let connection: AIConnection
            let recipient: MacOSReviewedAIAsk.Recipient

            init?(_ connection: AIConnection) {
                guard connection.protocolKind == .openAI, connection.taskKind == .text, connection.isConfigured,
                      connection.additionalParametersJSON == nil, let url = connection.completionURL,
                      let recipient = MacOSReviewedAIAsk.Recipient(endpoint: url, model: connection.model) else { return nil }
                self.connection = connection
                self.recipient = recipient
            }
        }

        var standard: Target?
        var mapped: [String: Target] = [:]

        init(state: AIConfiguration.State, selection: Selection) {
            guard state.enabled else { return }
            func resolve(_ id: UUID) -> Target? {
                let matches = state.connections.filter { $0.id == id }
                return matches.count == 1 ? Target(matches[0]) : nil
            }
            standard = selection.defaultID.flatMap(resolve)
            mapped = selection.aliases.filter { MacOSReviewedAIModels.recognizes($0.key) }.compactMapValues(resolve)
        }

        func target(_ alias: String?) -> Target? {
            if let alias { return mapped[alias] }
            return standard
        }
    }

    static func isSelectable(_ connection: AIConnection) -> Bool {
        Routes.Target(connection) != nil
    }

    let bridge: MacOSReviewedAIAsk
    private let live: OSAllocatedUnfairLock<Bool>
    private let broker: AIToolApprovalBroker
    private var observation: AnyCancellable?
    private var authorizationObservation: AnyCancellable?

    convenience init?(configuration: AIConfiguration, selection: Selection, extensionTitle: String, commandTitle: String,
                      broker: AIToolApprovalBroker, runtime: AIRuntime,
                      authorization: AnyPublisher<Bool, Never>? = nil,
                      verifyAuthorization: @escaping @Sendable () async -> Bool = { true },
                      readKey: @escaping @Sendable (AIConnection) throws -> String?) {
        self.init(state: configuration.state, changes: configuration.$state.eraseToAnyPublisher(), selection: selection,
                  extensionTitle: extensionTitle, commandTitle: commandTitle, broker: broker, runtime: runtime,
                  authorization: authorization, verifyAuthorization: verifyAuthorization, readKey: readKey)
    }

    init?(state: AIConfiguration.State, changes: AnyPublisher<AIConfiguration.State, Never>, selection: Selection,
          extensionTitle: String, commandTitle: String, broker: AIToolApprovalBroker, runtime: AIRuntime,
          authorization: AnyPublisher<Bool, Never>? = nil,
          verifyAuthorization: @escaping @Sendable () async -> Bool = { true },
          readKey: @escaping @Sendable (AIConnection) throws -> String?) {
        let routes = Routes(state: state, selection: selection)
        guard routes.standard != nil || !routes.mapped.isEmpty else { return nil }
        let live = OSAllocatedUnfairLock(initialState: true)
        self.live = live
        self.broker = broker
        let bridge = MacOSReviewedAIAsk(recipient: routes.standard?.recipient, modelMappings: routes.mapped.mapValues(\.recipient),
            isAuthorized: { live.withLock { $0 } }, approve: { request in
                guard let target = routes.target(request.modelSelector), target.recipient == request.recipient,
                      live.withLock({ $0 }), await verifyAuthorization(), live.withLock({ $0 }) else { return false }
                var fields = ["扩展": extensionTitle, "命令": commandTitle, "连接": target.connection.displayName,
                              "接收地址": target.recipient.endpoint.absoluteString, "模型": target.recipient.model,
                              "发送内容": request.prompt]
                fields["请求模型符号"] = request.modelSelector
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                guard let data = try? encoder.encode(fields) else { return false }
                return await broker.request(title: "向 AI 提供方发送扩展请求", arguments: String(decoding: data, as: UTF8.self))
            }, provideApproved: { approval in
                guard let target = routes.target(approval.request.modelSelector), approval.request.recipient == target.recipient else {
                    throw MacOSReviewedAIAsk.Failure.modelUnavailable
                }
                guard await verifyAuthorization() else { throw CancellationError() }
                let answer = try await runtime.generateReviewedExtensionText(approval: approval, selected: target.connection, readKey: readKey)
                guard await verifyAuthorization(), approval.isCurrent() else { throw CancellationError() }
                return answer
            })
        self.bridge = bridge
        observation = changes.sink { [weak bridge] state in
            guard Routes(state: state, selection: selection) != routes else { return }
            // Retire synchronously, including queued replies, before scheduling
            // UI cancellation. Returning to the old configuration cannot revive it.
            live.withLock { $0 = false }
            Task { @MainActor in bridge?.revoke() }
        }
        authorizationObservation = authorization?.sink { [weak bridge] authorized in
            guard !authorized else { return }
            live.withLock { $0 = false }
            Task { @MainActor in bridge?.revoke() }
        }
    }

    func retire() {
        live.withLock { $0 = false }
        bridge.revoke()
        broker.cancel()
        observation = nil
        authorizationObservation = nil
    }
}

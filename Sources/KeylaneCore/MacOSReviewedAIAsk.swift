import Foundation
import os

/// Synthetic-only composition seam. It does not know about accounts, keychains,
/// provider transports or settings. The production view never instantiates it.
@MainActor package final class MacOSReviewedAIAsk {
    package struct Recipient: Equatable, Sendable {
        package let endpoint: URL
        package let model: String

        package init?(endpoint: URL, model: String) {
            guard endpoint.scheme == "https", endpoint.host != nil, endpoint.user == nil, endpoint.password == nil,
                  endpoint.fragment == nil, endpoint.query == nil, !model.isEmpty, model.utf8.count <= 128 else { return nil }
            self.endpoint = endpoint
            self.model = model
        }
    }

    package struct Request: Equatable, Sendable {
        package let commandID: String
        package let installation: StoreRuntimeBridge.Installation
        package let prompt: String
        package let modelSelector: String?
        package let recipient: Recipient

        package init(commandID: String, installation: StoreRuntimeBridge.Installation,
                     prompt: String, modelSelector: String?, recipient: Recipient) {
            self.commandID = commandID
            self.installation = installation
            self.prompt = prompt
            self.modelSelector = modelSelector
            self.recipient = recipient
        }
    }

    package enum Failure: Error { case unavailable, modelUnavailable, denied, limit, timedOut }
    private final class Lease: Sendable {
        let isCurrent = OSAllocatedUnfairLock(initialState: true)
        func retire() { isCurrent.withLock { $0 = false } }
    }

    struct Answer: Sendable {
        let text: String
        let isCurrent: @Sendable () -> Bool
    }

    private var recipient: Recipient?
    private var modelMappings: [String: Recipient]
    private var lease = Lease()
    private var active: (id: UUID, task: Task<String, Error>)?
    private let approve: @MainActor @Sendable (Request) async -> Bool
    private let provide: @MainActor @Sendable (Request) async throws -> String
    private let timeout: Duration

    package init(recipient: Recipient?, modelMappings: [String: Recipient] = [:], timeout: Duration = .seconds(15),
                 approve: @escaping @MainActor @Sendable (Request) async -> Bool,
                 provide: @escaping @MainActor @Sendable (Request) async throws -> String) {
        self.recipient = recipient
        self.modelMappings = modelMappings.filter { MacOSReviewedAIModels.recognizes($0.key) }
        self.timeout = min(max(.milliseconds(1), timeout), .seconds(15))
        self.approve = approve
        self.provide = provide
    }

    package func updateRecipient(_ next: Recipient?) {
        updateRoutes(defaultRecipient: next, modelMappings: modelMappings)
    }

    package func updateRoutes(defaultRecipient next: Recipient?, modelMappings: [String: Recipient]) {
        let routes = modelMappings.filter { MacOSReviewedAIModels.recognizes($0.key) }
        guard next != recipient || routes != self.modelMappings else { return }
        revoke()
        recipient = next
        self.modelMappings = routes
    }

    package func revoke() {
        lease.retire()
        lease = Lease()
        recipient = nil
        modelMappings.removeAll()
        active?.task.cancel()
    }

    func ask(_ prompt: String, modelSelector: String? = nil, commandID: String, installation: StoreRuntimeBridge.Installation,
             isCurrent: @escaping @Sendable () -> Bool,
             isVisible: @escaping @MainActor @Sendable () -> Bool) async throws -> Answer {
        guard (1...4096).contains(prompt.utf8.count), !prompt.utf8.contains(0), active == nil,
              isCurrent(), isVisible() else { throw Failure.unavailable }
        try Task.checkCancellation()
        let target: Recipient
        if let modelSelector {
            guard MacOSReviewedAIModels.recognizes(modelSelector), let mapped = modelMappings[modelSelector] else {
                throw Failure.modelUnavailable
            }
            target = mapped
        } else {
            guard let recipient else { throw Failure.unavailable }
            target = recipient
        }
        let request = Request(commandID: commandID, installation: installation, prompt: prompt, modelSelector: modelSelector, recipient: target)
        let lease = self.lease, deadline = timeout, id = UUID()
        let current: @Sendable () -> Bool = { isCurrent() && lease.isCurrent.withLock { $0 } }
        let task = Task { [approve, provide] in
            try Task.checkCancellation()
            guard current(), isVisible() else { throw CancellationError() }
            guard await approve(request) else { throw Failure.denied }
            try Task.checkCancellation()
            guard current(), isVisible() else { throw CancellationError() }
            return try await withThrowingTaskGroup(of: String.self) { group in
                group.addTask { @MainActor in
                    try Task.checkCancellation()
                    guard current(), isVisible() else { throw CancellationError() }
                    return try await provide(request)
                }
                group.addTask {
                    try await Task.sleep(for: deadline)
                    throw Failure.timedOut
                }
                defer { group.cancelAll() }
                guard let result = try await group.next() else { throw Failure.unavailable }
                return result
            }
        }
        active = (id, task)
        defer { if active?.id == id { active = nil } }
        let text = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        try Task.checkCancellation()
        guard current(), isVisible() else { throw CancellationError() }
        guard (1...8192).contains(text.utf8.count) else { throw Failure.limit }
        return .init(text: text, isCurrent: current)
    }
}

import Foundation
import KeylaneCore

/// One transport loop for conversations and module actions. No UI, sources or history here.
final class AIRunHandle {
    let id = UUID()
    private var task: Task<Void, Never>?
    private var active = true
    func cancel() { active = false; task?.cancel(); task = nil }
    deinit { task?.cancel() }

    static func start(runtime: AIRuntime, connection: AIConnection,
                      readKey: @escaping @Sendable (AIConnection) throws -> String?, messages: [AIMessage],
                      prepareTools: @escaping @MainActor () throws -> AIToolRun? = { nil },
                      progress: @escaping (AIResponseEvent) -> Void,
                      text: @escaping (String) -> Void,
                      completion: @escaping (Result<Int?, Error>) -> Void) -> AIRunHandle {
        let handle = AIRunHandle()
        handle.task = Task { @MainActor [weak handle] in
            var httpTools: AIToolRun?
            do {
                try Task.checkCancellation()
                let tools = try prepareTools()
                if !connection.protocolKind.isSubscription, let tools, !tools.catalog.definitions.isEmpty {
                    httpTools = tools
                }
                let outputTools = httpTools
                let usage = try await runtime.generate(connection: connection, readKey: readKey, messages: messages, tools: tools,
                    progress: { @MainActor event in
                        if let outputTools {
                            guard (try? await AIToolHTTPTransport.validateOutput(outputTools)) != nil,
                                  outputTools.publicationScopeIsCurrent() else { return }
                        }
                        if handle?.active == true { progress(event) }
                    }) { @MainActor delta in
                        if let outputTools {
                            try await AIToolHTTPTransport.validateOutput(outputTools)
                            guard outputTools.publicationScopeIsCurrent() else { throw AIToolHTTPTransport.AuthorizationExpired() }
                        }
                        guard handle?.active == true else { throw CancellationError() }
                        text(delta)
                }
                if let httpTools {
                    try await AIToolHTTPTransport.validateOutput(httpTools)
                    guard httpTools.publicationScopeIsCurrent() else { throw AIToolHTTPTransport.AuthorizationExpired() }
                }
                guard let handle, handle.active else { return }
                handle.active = false; handle.task = nil; completion(.success(usage))
            } catch {
                var terminalError = error
                if let httpTools {
                    do { try await AIToolHTTPTransport.validateOutput(httpTools) }
                    catch { terminalError = error }
                    if !httpTools.publicationScopeIsCurrent() { terminalError = AIToolHTTPTransport.AuthorizationExpired() }
                }
                guard let handle, handle.active else { return }
                handle.active = false; handle.task = nil; completion(.failure(terminalError))
            }
        }
        return handle
    }
}

// Presentation-only catalog edits do not change an in-flight request's destination.
extension AIConnection {
    var executionSnapshot: AIConnection {
        var value = self; value.name = ""; value.hiddenFromPicker = nil; value.catalogName = nil
        return value
    }
}

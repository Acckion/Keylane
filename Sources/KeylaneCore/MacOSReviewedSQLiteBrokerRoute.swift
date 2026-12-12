import Foundation

/// Optional first-party projection for the existing SQLite broker. The guest
/// cannot create mappings; exact scope and read authority come from the host.
enum MacOSReviewedSQLiteBrokerRoute {
    /// Must run before entering ticket.commitMacOSEffects: binding and
    /// authorization callbacks can themselves inspect the ticket lease.
    @MainActor static func prepareFrame(
        controller: MacOSReviewedSQLiteReferenceController,
        scope: MacOSReviewedSQLiteReferenceController.Scope,
        requests: [MacOSReviewedDataBroker.Command], revision: Int,
        bindScope: @escaping @MainActor @Sendable (MacOSReviewedSQLiteReferenceController.Scope) -> Bool,
        isVisible: @escaping @MainActor @Sendable () -> Bool,
        isAuthorized: @escaping @Sendable () -> Bool
    ) throws -> [Int: @Sendable () async -> MacOSReviewedDataBroker.Reply] {
        guard isVisible(), isAuthorized() else { throw MacOSRestrictedNoViewDriver.Failure.rejected }
        if revision == 0 {
            guard bindScope(scope), controller.hasBinding(scope: scope) else { throw MacOSRestrictedNoViewDriver.Failure.rejected }
        }
        var routes: [Int: @Sendable () async -> MacOSReviewedDataBroker.Reply] = [:]
        for request in requests where request.kind == .sqlite {
            guard let name = request.url, !MacOSReviewedFileSelection.isToken(name), let statement = request.statement else { continue }
            if let route = prepare(controller: controller, scope: scope, name: name, statement: statement,
                                   requestID: request.id, isVisible: isVisible, isAuthorized: isAuthorized) {
                routes[request.id] = route
            }
        }
        return routes
    }

    @MainActor static func prepare(
        controller: MacOSReviewedSQLiteReferenceController,
        scope: MacOSReviewedSQLiteReferenceController.Scope,
        name: String, statement: String, requestID: Int,
        isVisible: @escaping @MainActor @Sendable () -> Bool,
        isAuthorized: @escaping @Sendable () -> Bool
    ) -> (@Sendable () async -> MacOSReviewedDataBroker.Reply)? {
        guard isAuthorized(), isVisible(),
              let lease = controller.prepare(scope: scope, virtualName: name),
              let validAtDelivery = controller.publicationCheck(lease) else { return nil }
        return {
            guard !Task.isCancelled, isAuthorized(), await isVisible(), !Task.isCancelled,
                  let database = await controller.read(lease), !Task.isCancelled,
                  await isVisible(), !Task.isCancelled, isAuthorized() else {
                return .init(id: requestID, error: "unavailable")
            }
            return .init(id: requestID, sqlite: .init(database: database, statement: statement),
                         publication: { isAuthorized() && validAtDelivery() })
        }
    }
}

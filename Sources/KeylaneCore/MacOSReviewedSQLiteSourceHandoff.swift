import Foundation

/// First-party-only coordinator for a user-selected standalone database.
/// It does not present UI, enumerate paths, or register an extension command.
@MainActor package final class MacOSReviewedSQLiteSourceHandoff {
    package let controller = MacOSReviewedSQLiteReferenceController()
    private let installationID: UUID
    private let commandID: String
    private let generation: UInt64
    private let virtualName: String
    private let isVisible: @MainActor @Sendable () -> Bool
    private var selection = MacOSReviewedFileSelection()
    private var token: String?
    private var activeScope: MacOSReviewedSQLiteReferenceController.Scope?
    private var retired = false

    /// The virtual name is declared by first-party code, never derived from a
    /// guest path or the selected host URL. An original leading `//` is kept.
    package init?(installationID: UUID, commandID: String, generation: UInt64,
                  virtualName: String, isVisible: @escaping @MainActor @Sendable () -> Bool) {
        let zero = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
        guard installationID != zero, generation > 0, !commandID.isEmpty,
              commandID.utf8.count <= 256,
              !commandID.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              MacOSReviewedSQLiteReferenceController.validVirtualName(virtualName) else { return nil }
        self.installationID = installationID; self.commandID = commandID; self.generation = generation
        self.virtualName = virtualName; self.isVisible = isVisible
    }

    /// Called only after an explicit first-party selection. Invalid or missing
    /// input preserves the previous selection and its lease.
    @discardableResult package func select(file: URL) -> Bool {
        guard currentVisitIsVisible() else { return false }
        var candidate = MacOSReviewedFileSelection()
        guard let reference = candidate.replace(field: "database", picks: [file])?.first,
              candidate.containsCurrentToken(reference.token),
              candidate.prepareSQLite(token: reference.token) != nil else { return false }
        controller.revoke(); selection.retire()
        selection = candidate; token = reference.token; activeScope = nil
        return true
    }

    /// Use as Presentation.bindSQLiteVirtualScope. No file is opened here.
    @discardableResult package func bind(scope: MacOSReviewedSQLiteReferenceController.Scope) -> Bool {
        guard currentVisitIsVisible(), scope.installationID == installationID,
              scope.commandID.utf8.elementsEqual(commandID.utf8), scope.generation == generation,
              let token, selection.containsCurrentToken(token) else { return false }
        let previous = activeScope
        activeScope = scope
        let ok = controller.bind(scope: scope, virtualName: virtualName, selection: selection, token: token,
            isCurrent: { [weak self] in
                guard let self else { return false }
                return self.currentVisitIsVisible() && self.activeScope == scope && self.selection.containsCurrentToken(token)
            })
        if !ok { activeScope = previous }
        return ok
    }

    private func currentVisitIsVisible() -> Bool {
        guard !retired else { return false }
        guard isVisible() else { retire(); return false }
        return true
    }

    /// The host must call this synchronously when the page or selection retires.
    package func retire() {
        guard !retired else { return }
        retired = true; activeScope = nil; token = nil
        selection.retire(); controller.revoke()
    }
}

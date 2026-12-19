/// A pointer gesture may target a different row from the guest's current action.
/// A submitted selection can authorize only its immediate, matching reply.
package struct ExtensionListPointerActivation {
    private struct Request {
        let rowID: String
        let requestedAt: Int
        var selectionSentAt: Int?
    }

    private var pending: Request?

    package init() {}

    package mutating func request(rowID: String, at revision: Int) {
        pending = Request(rowID: rowID, requestedAt: revision)
    }

    package mutating func didSubmitSelection(rowID: String?, at revision: Int) {
        guard let pending, revision >= pending.requestedAt, pending.selectionSentAt == nil else { return }
        guard revision == pending.requestedAt, rowID == pending.rowID else { cancel(); return }
        self.pending?.selectionSentAt = revision
    }

    package mutating func actionRow(acknowledgedRow: String?, revision: Int, ready: Bool) -> String? {
        guard let request = pending else { return nil }
        if let submitted = request.selectionSentAt {
            guard revision > submitted else { return nil }
            // A later timer/data frame cannot revive a gesture that failed to land.
            pending = nil
            guard revision - submitted == 1, acknowledgedRow == request.rowID, ready else { return nil }
        } else {
            // A click on the already-authoritative row uses the current frame.
            if revision > request.requestedAt { pending = nil; return nil }
            guard revision == request.requestedAt, acknowledgedRow == request.rowID, ready else { return nil }
            pending = nil
        }
        return request.rowID
    }

    package mutating func cancel() {
        pending = nil
    }
}

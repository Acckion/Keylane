import Foundation

/// A paste owns its window retention until it completes or the user cancels it.
public struct LauncherPaste {
    public struct Request {
        fileprivate let id: UUID
        public let keepsLauncherOpen: Bool
    }

    private var current: Request?

    public init() {}

    public var isPending: Bool { current != nil }
    public var keepsLauncherOpen: Bool { current?.keepsLauncherOpen == true }

    public mutating func begin(keepingLauncherOpen: Bool) -> Request? {
        guard current == nil else { return nil }
        let request = Request(id: UUID(), keepsLauncherOpen: keepingLauncherOpen)
        current = request
        return request
    }

    public func isCurrent(_ request: Request) -> Bool { current?.id == request.id }

    public mutating func finish(_ request: Request) {
        if isCurrent(request) { cancel() }
    }

    public mutating func cancel() { current = nil }
}

/// Selection survives a reordered result snapshot. A removed selection remains
/// unresolved until the user selects another result or starts a new query.
public struct LauncherResultSelection {
    public var id: CommandID? { didSet { automatic = false } }
    private var automatic = false

    public init(id: CommandID? = nil) { self.id = id }

    public mutating func preferCommand(over files: Set<CommandID>, first: CommandID?) {
        guard automatic, let id, files.contains(id), let first, !files.contains(first) else { return }
        self.id = first
        automatic = true
    }

    public mutating func selectDefault(_ first: CommandID?) {
        if id == nil { id = first; automatic = true }
    }

    public func index<Item>(in results: [Item], identifiedBy key: KeyPath<Item, CommandID>) -> Int? {
        guard let id else { return nil }
        return results.firstIndex { $0[keyPath: key] == id }
    }

    package mutating func selectPendingReturnTarget<Item>(
        in results: [Item], query: String, selectionQuery: inout String,
        identifiedBy key: KeyPath<Item, CommandID>, canActivate: (Item) -> Bool
    ) -> Item? {
        let target: Item?
        if selectionQuery == query, let id {
            target = results.first { $0[keyPath: key] == id }
        } else {
            target = results.first
        }
        guard let target, canActivate(target) else { return nil }
        selectionQuery = query
        id = target[keyPath: key]
        return target
    }

    public mutating func move<Item>(by delta: Int, in results: [Item], identifiedBy key: KeyPath<Item, CommandID>) {
        guard !results.isEmpty else { return }
        let destination = index(in: results, identifiedBy: key).map {
            NavigationBounds.move($0, by: delta, count: results.count)
        } ?? 0
        id = results[destination][keyPath: key]
    }
}

public enum LauncherActionSelection {
    package struct SubmenuPath {
        private var entries: [(id: String, parentQuery: String?)] = []
        package init() {}
        package var ids: [String] { entries.map(\.id) }
        package var isExtension: Bool { entries.last?.parentQuery != nil }

        package mutating func enter(id: String, query: String, filtersLocally: Bool?) {
            entries.append((id, filtersLocally == nil ? nil : query))
        }

        package mutating func leave() -> (id: String, parentQuery: String?)? {
            guard let entry = entries.popLast() else { return nil }
            return (entry.id, entry.parentQuery)
        }

        // Retain source order and section boundaries. Rank only the initial
        // highlight, keeping a manual selection until it leaves the live list.
        package func preferredID<Row>(in rows: [Row], query: String, selectedID: String?, filtersLocally: Bool, autoFocusID: String? = nil,
                                      id: (Row) -> String, title: (Row) -> String, enabled: (Row) -> Bool) -> String? {
            if let selectedID {
                // A stale Return must not run a replacement before reconciliation.
                return rows.contains(where: { id($0) == selectedID && enabled($0) }) ? selectedID : nil
            }
            let needle = SearchRanker.Query(query)
            if needle.isEmpty, let autoFocusID, rows.contains(where: { id($0) == autoFocusID && enabled($0) }) {
                return autoFocusID
            }
            let rank = filtersLocally && !needle.isEmpty
            var best: (id: String, score: (Int, Int))?
            for row in rows where enabled(row) && id(row) != "back" {
                guard rank else { return id(row) }
                guard let score = SearchRanker.submenuRank(SearchRanker.prepareName(title(row)), query: needle) else { continue }
                if let best, best.score >= score { continue }
                best = (id(row), score)
            }
            return best?.id
        }
    }

    /// Observe only changes that can move the selection or start a new search.
    package struct ScrollRequest: Equatable {
        private let query: String
        private let ids: [String]
        package let target: String?

        package init(query: String, ids: [String], selectedID: String?) {
            self.query = query
            self.ids = ids
            target = selectedID.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first
        }
    }

    public static func reconcile(_ selectedID: String?, enabledIDs: [String]) -> String? {
        if let selectedID, enabledIDs.contains(selectedID) { return selectedID }
        return enabledIDs.first
    }
}

/// One logical page can enter, suspend while hidden, and resume on the same
/// route. Showing an already active page and hiding twice have no side effects.
public struct LauncherPagePresentation {
    /// Only an opted-in page may replace an explicitly supplied query with its entry result.
    /// Returning to a page preserves its saved draft unless the caller supplied a new query.
    public static func entryQuery(explicit: String?, pageResult: String?, restored: String?,
                                  pageConsumesEntryQuery: Bool = false) -> String? {
        guard restored == nil || explicit != nil else { return nil }
        return pageConsumesEntryQuery ? pageResult ?? explicit : explicit ?? pageResult
    }

    /// Existing drafts are restored locally without invoking entry actions.
    public enum EntryIntent: Equatable {
        case standard, query(String), existingDraft

        public func resolve(current: String, restored: String?, pageConsumesEntryQuery: Bool,
                            existingDraft: () -> String?, enter: (String) -> String?) -> String? {
            if self == .existingDraft { return existingDraft() }
            let explicit: String?
            if case .query(let query) = self { explicit = query } else { explicit = nil }
            return LauncherPagePresentation.entryQuery(explicit: explicit, pageResult: enter(explicit ?? current),
                restored: restored, pageConsumesEntryQuery: pageConsumesEntryQuery)
        }
    }

    public enum Activation: Equatable { case enter, resume }

    public struct Change {
        public let previousPage: PageID?
        public let deactivation: PageID?
        public let activation: Activation?
    }

    public private(set) var page: PageID
    public private(set) var visible = false
    public struct ActionContext: Equatable {
        fileprivate let page: PageID
        fileprivate let visit: UInt64
        fileprivate let selectionID: String?
    }

    private var visit: UInt64 = 0
    private var activationID: UUID?
    private var entered = false

    public init(page: PageID = .root) { self.page = page }

    public func actionContext(page: PageID, activationID: UUID?, selectionID: String?) -> ActionContext? {
        guard visible, self.page == page, self.activationID == activationID else { return nil }
        return .init(page: page, visit: visit, selectionID: selectionID)
    }

    public mutating func update(page next: PageID, visible showing: Bool, activationID nextActivationID: UUID? = nil) -> Change {
        let previous = page
        let changed = previous != next || activationID != nextActivationID
        let deactivation = visible && (!showing || changed) ? previous : nil
        let activates = showing && (!visible || changed)
        if changed || visible != showing { visit &+= 1 }
        if changed { entered = false }
        let activation: Activation? = activates ? (entered ? .resume : .enter) : nil
        if activates { entered = true }
        page = next
        activationID = nextActivationID
        visible = showing
        return Change(previousPage: changed ? previous : nil, deactivation: deactivation, activation: activation)
    }
}

public enum LauncherEscapeBehavior: String {
    case backOrClose, closeWindow

    public func returnsToParent(from page: PageID) -> Bool {
        self == .backOrClose && page != .root
    }
}

/// Keeps a parent's query only while the launcher is following its declared child routes.
public struct LauncherPageHistory {
    private struct Visit {
        let parent: PageID
        let child: PageID
        let query: String
    }

    private var visits: [Visit] = []

    public init() {}

    public mutating func transition(from previous: PageID, to current: PageID,
                                    parentOfCurrent: PageID?, query: String) -> String? {
        if let visit = visits.last, visit.child == previous, visit.parent == current {
            visits.removeLast()
            return visit.query
        }
        if previous != current, parentOfCurrent == previous, previous != .root {
            visits.append(Visit(parent: previous, child: current, query: query))
        } else {
            visits.removeAll()
        }
        return nil
    }
}

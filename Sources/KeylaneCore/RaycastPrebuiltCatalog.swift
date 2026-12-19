import Foundation

extension RaycastPrebuiltImport {
    /// Metadata only. Import rechecks the complete package before publication.
    package static func discover(config: URL, inbox: URL) throws -> [Item] {
        let occupied = try PrebuiltDirectory(url: inbox).names(limit: 4096)
        guard let configRoot = try? PrebuiltDirectory(url: config) else { return [] }
        let roots = ["raycast", "raycast-x"].compactMap {
            try? configRoot.directory($0).directory("extensions")
        }
        return try catalog(roots, excluding: Set(occupied.map { $0.lowercased() }), requireNamedFolder: false)
    }

    package static func inventory(inbox: URL) throws -> [Item] {
        try catalog([PrebuiltDirectory(url: inbox)], excluding: [], requireNamedFolder: true)
    }

    private static func catalog(_ roots: [PrebuiltDirectory], excluding occupied: Set<String>,
                                requireNamedFolder: Bool) throws -> [Item] {
        var remaining = 64 << 20
        var seen = occupied
        var items = [Item]()
        for root in roots {
            for child in try root.names(limit: 4096).sorted() where !child.hasPrefix(".") {
                guard remaining > 0 else { throw CocoaError(.fileReadTooLarge) }
                guard let candidate = try? root.directory(child),
                      let item = try? metadata(candidate, remaining: &remaining, checkName: { _ in }).item,
                      !requireNamedFolder || item.name == child,
                      seen.insert(item.name.lowercased()).inserted else { continue }
                items.append(item)
            }
        }
        return items.sorted {
            let order = $0.title.localizedCaseInsensitiveCompare($1.title)
            return order == .orderedSame ? $0.name < $1.name : order == .orderedAscending
        }
    }
}

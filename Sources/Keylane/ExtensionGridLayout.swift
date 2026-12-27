import KeylaneCore
import SwiftUI

/// Use the same filtered sections and column counts for rendering and keyboard movement.
struct ExtensionGridLayout {
    typealias Snapshot = MacOSReviewedViewSession.ListSnapshot
    typealias Selection = ResultGridSelection<String>
    private static let insets: [String: CGFloat] = ["zero": 0, "sm": 4, "md": 8, "lg": 16]

    let grid: Snapshot.Grid
    let sections: [ResultGridSection<Snapshot.Row>]
    private let filled: Set<String>

    init(_ grid: Snapshot.Grid, sections source: [Snapshot.Section]) {
        self.grid = grid
        sections = source.enumerated().map { index, section in
            .init(id: String(index), title: section.title ?? "", subtitle: section.subtitle, items: section.rows,
                  columns: section.grid?.columns, inset: section.grid.flatMap { Self.insets[$0.inset] },
                  aspectRatio: section.grid.map { CGFloat($0.aspectRatio) })
        }
        filled = Set(source.filter { ($0.grid ?? grid).fit == "fill" }.flatMap { $0.rows.map(\.id) })
    }

    func selection(_ id: String?) -> Selection? {
        guard let id, let section = sections.first(where: { $0.items.contains { $0.id == id } }) else { return nil }
        return Selection(sectionID: section.id, itemID: id)
    }

    @MainActor func content<Tile: View, Empty: View>(
        selected: String?, select: @escaping (String) -> Void, reachedEnd: @escaping (String) -> Void,
        @ViewBuilder tile: @escaping (Snapshot.Row, Bool) -> Tile, @ViewBuilder emptyState: @escaping () -> Empty
    ) -> some View {
        ResultGrid(sections: sections,
            selection: Binding(get: { selection(selected) }, set: { if let id = $0?.itemID { select(id) } }),
            columnCount: grid.columns, showsCounts: false, contentInset: Self.insets[grid.inset] ?? 8,
            tileAspectRatio: grid.aspectRatio, reachedEnd: { reachedEnd($0.id) },
            caption: { $0.gridCaption }, captionSubtitle: { $0.subtitle },
            itemTitle: { row in
                let labels = [row.gridCaption, row.subtitle ?? ""].filter { !$0.isEmpty }
                return labels.isEmpty ? row.gridTooltip ?? row.glyph ?? row.title : labels.joined(separator: ", ")
            }, itemTooltip: { $0.gridTooltip }, tile: { tile($0, filled.contains($0.id)) }, emptyState: emptyState)
    }
}

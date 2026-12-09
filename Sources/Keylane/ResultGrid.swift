import SwiftUI
import KeylaneCore

struct ResultGridSection<Item: Identifiable>: Identifiable {
    let id: String
    let title: String
    let items: [Item]
    var columns: Int? = nil
    var inset: CGFloat? = nil
    var aspectRatio: CGFloat? = nil
}

/// Includes the section so an item can appear in both Recents and a category.
struct ResultGridSelection<ItemID: Hashable>: Hashable {
    let sectionID: String
    let itemID: ItemID

    static func retaining<Item>(_ current: Self?, in sections: [ResultGridSection<Item>]) -> Self?
    where Item.ID == ItemID {
        if let current, sections.first(where: { $0.id == current.sectionID })?.items.contains(where: { $0.id == current.itemID }) == true {
            return current
        }
        guard let first = sections.first(where: { !$0.items.isEmpty }), let item = first.items.first else { return nil }
        return Self(sectionID: first.id, itemID: item.id)
    }

    func moving<Item>(_ delta: Int, vertical: Bool, columns: Int, in sections: [ResultGridSection<Item>]) -> Self
    where Item.ID == ItemID {
        if vertical, sections.contains(where: { $0.columns != nil }),
           let group = sections.firstIndex(where: { $0.id == sectionID }),
           let item = sections[group].items.firstIndex(where: { $0.id == itemID }) {
            let visualRows = sections.enumerated().flatMap { offset, section -> [(group: Int, start: Int, count: Int)] in
                let width = max(1, section.columns ?? columns)
                return stride(from: 0, to: section.items.count, by: width)
                    .map { (offset, $0, min(width, section.items.count - $0)) }
            }
            if let row = visualRows.firstIndex(where: { $0.group == group && ($0.start..<($0.start + $0.count)).contains(item) }),
               visualRows.indices.contains(row + delta) {
                let target = visualRows[row + delta]
                let index = target.start + min(item - visualRows[row].start, target.count - 1)
                return Self(sectionID: sections[target.group].id, itemID: sections[target.group].items[index].id)
            }
            return self
        }
        guard let section = sections.firstIndex(where: { $0.id == sectionID }),
              let item = sections[section].items.firstIndex(where: { $0.id == itemID }),
              let target = NavigationBounds.moveGrid(section: section, item: item, by: delta,
                                                     vertical: vertical, columns: columns, counts: sections.map { $0.items.count })
        else { return self }
        let group = sections[target.section]
        return Self(sectionID: group.id, itemID: group.items[target.item].id)
    }

}

/// Reusable launcher grid. The caller owns filtering, selection and activation.
struct ResultGrid<Item: Identifiable, Tile: View, EmptyState: View>: View {
    let sections: [ResultGridSection<Item>]
    @Binding var selection: ResultGridSelection<Item.ID>?
    var columnCount = 8
    var showsCounts = true
    var contentInset: CGFloat = 8
    var tileAspectRatio: CGFloat = 1
    var reachedEnd: ((Item) -> Void)? = nil
    var caption: ((Item) -> String)? = nil
    var subtitle: ((Item) -> String?)? = nil
    var loadingTitle: String? = nil
    let itemTitle: (Item) -> String
    var activate: ((Item) -> Void)? = nil
    @ViewBuilder let tile: (Item) -> Tile
    @ViewBuilder let emptyState: () -> EmptyState

    private let spacing: CGFloat = 8

    var body: some View {
        let visibleSections = sections.filter { !$0.items.isEmpty }
        ScrollViewReader { proxy in
            ResultListScrollView {
                if visibleSections.isEmpty {
                    emptyState().frame(maxWidth: .infinity)
                }
                ForEach(visibleSections) { section in
                    VStack(alignment: .leading, spacing: spacing) {
                        if !section.title.isEmpty || showsCounts { HStack(spacing: 10) {
                            Text(section.title)
                            if showsCounts {
                                Text(section.items.count.formatted())
                                    .monospacedDigit()
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .font(VisualStyle.sectionText)
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader) }

                        let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: spacing),
                                            count: max(1, section.columns ?? columnCount))
                        LazyVGrid(columns: columns, spacing: spacing) {
                            ForEach(section.items) { item in
                                let id = ResultGridSelection(sectionID: section.id, itemID: item.id)
                                VStack(alignment: .leading, spacing: 7) {
                                    ResultGridTile(selected: selection == id, inset: section.inset ?? contentInset, aspectRatio: section.aspectRatio ?? tileAspectRatio) {
                                        if selection != id { selection = id }
                                        activate?(item)
                                    } content: {
                                        tile(item)
                                    }
                                    .accessibilityLabel(itemTitle(item))
                                    if let caption {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(caption(item)).font(VisualStyle.rowText).lineLimit(1)
                                            if let text = subtitle?(item), !text.isEmpty {
                                                Text(verbatim: text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                            }
                                        }.accessibilityHidden(true)
                                    }
                                }
                                .help(itemTitle(item))
                                .id(id)
                                .onAppear {
                                    if section.id == visibleSections.last?.id, item.id == section.items.last?.id {
                                        reachedEnd?(item)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.vertical, spacing)
                }
                if !visibleSections.isEmpty, let loadingTitle {
                    ResultContentLoadingLabel(title: loadingTitle)
                }
            }
            .onChange(of: selection) { _, value in
                if let value { proxy.scrollTo(value) }
            }
            .onChange(of: columnCount) { _, _ in
                if let selection { proxy.scrollTo(selection) }
            }
        }
    }
}

/// Paints host-owned media only. Loading and authorization remain with its caller.
struct ResultTileArtwork: View {
    enum Content {
        case glyph(String, size: CGFloat)
        case raster(NSImage, mode: ContentMode)
        case swatch(Color)
    }

    let content: Content

    var body: some View {
        Group {
            switch content {
            case .glyph(let text, let size):
                Text(verbatim: text).font(.system(size: size)).lineLimit(1).minimumScaleFactor(0.55)
            case .raster(let image, let mode):
                Image(nsImage: image).resizable().aspectRatio(contentMode: mode)
            case .swatch(let color):
                Rectangle().fill(color)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct ResultGridTile<Content: View>: View {
    let selected: Bool
    let inset: CGFloat
    let aspectRatio: CGFloat
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11)
        Button(action: action) {
            Color.clear
                .aspectRatio(aspectRatio, contentMode: .fit)
                .overlay { content().padding(inset) }
                .background {
                    if selected { shape.fill(ThemeSelectionStyle(normalOpacity: 0.14, increasedOpacity: 0.24)) }
                    else { shape.fill(.primary.opacity(hovered ? 0.10 : 0.05)) }
                }
                .clipShape(shape)
                .overlay {
                    if selected { shape.strokeBorder(.primary.opacity(0.85), lineWidth: 2) }
                }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

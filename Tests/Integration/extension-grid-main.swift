import AppKit
import JavaScriptCore
import SwiftUI
@testable import KeylaneCore

// An offscreen content view reports its actual geometry after SwiftUI applies
// the section's column count, aspect ratio and inset. No window or guest runs.
private final class TileProbe: NSView {
    var tileID = ""
    var fills = false
}

private struct TileContent: NSViewRepresentable {
    let id: String
    let fills: Bool
    func makeNSView(context: Context) -> TileProbe { TileProbe() }
    func updateNSView(_ view: TileProbe, context: Context) {
        view.tileID = id
        view.fills = fills
    }
}

@main
@MainActor
struct ExtensionGridCheck {
    private static func snapshot(rootRatio: String = "Grid.AspectRatio.SixteenToNine",
                                 groupRatio: String = "Grid.AspectRatio.ThreeToTwo") throws -> ExtensionGridLayout.Snapshot {
        guard let context = JSContext() else { throw CocoaError(.coderReadCorrupt) }
        let result = context.evaluateScript("""
        (() => {
          const grants = new Set(), bind = () => {};
          const h = (type, props, ...children) =>
            ({ type, props, children: children.flat().filter(c => c != null) });
          \(MacOSReviewedRaycastListAdapter.source)
          const item = id => Grid.Item({ id, title: "Tile " + id, content: "★",
            subtitle: id === "d" ? "Featured pick" : "Subtitle " + id });
          const menu = Grid.Dropdown({ children: [
            Grid.Dropdown.Item({ value: "all", title: "All" }),
            Grid.Dropdown.Section({ title: "Palette", children: [
              Grid.Dropdown.Item({ value: "fire", title: "Orange", keywords: ["amber", "橙色"],
                icon: { source: "circle-filled-16", tintColor: { light: "#f00", dark: "#0000ff" } } }),
              Grid.Dropdown.Item({ value: "sea", title: "Blue" })
            ] })
          ] });
          const grid = Grid({ columns: 3, aspectRatio: \(rootRatio), inset: Grid.Inset.Zero,
            searchBarAccessory: menu, children: [item("a"), item("b"), item("c"),
              Grid.Section({ title: "Empty", children: [] }),
              Grid.Section({ title: "Featured", subtitle: "Two", columns: 2, aspectRatio: \(groupRatio),
                inset: Grid.Inset.Small, fit: Grid.Fit.Fill, children: [item("d"), item("e")] }),
              Grid.Section({ title: "Last", children: item("f") })] });
          return JSON.stringify({ pageID: 1, markdown: "", actions: [], list: listProjection(grid, 1, 0).list });
        })()
        """)
        guard context.exception == nil, let text = result?.toString() else { throw CocoaError(.coderReadCorrupt) }
        let detail = try JSONDecoder().decode(MacOSReviewedViewSession.Detail.self, from: Data(text.utf8))
        guard let list = detail.list, list.valid else { throw CocoaError(.coderReadCorrupt) }
        return list
    }

    private static func measure(_ layout: ExtensionGridLayout, width: CGFloat, scheme: ColorScheme,
                                selected: String?) -> [String: CGRect] {
        let content = layout.content(selected: selected, select: { _ in }, reachedEnd: { _ in }) { row, fills in
            TileContent(id: row.id, fills: fills)
        } emptyState: {
            TileContent(id: "empty", fills: false).frame(height: 20)
        }
        let host = NSHostingView(rootView: content.environment(\.colorScheme, scheme))
        host.frame = NSRect(x: 0, y: 0, width: width, height: 1000)
        host.layoutSubtreeIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            fatalError("Could not draw offscreen grid")
        }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        var rects: [String: CGRect] = [:]
        func collect(_ view: NSView) {
            if let probe = view as? TileProbe {
                precondition(rects[probe.tileID] == nil, "Duplicate tile")
                precondition(probe.fills == ["d", "e"].contains(probe.tileID), "Incorrect fill mode")
                rects[probe.tileID] = probe.convert(probe.bounds, to: host)
            }
            for child in view.subviews { collect(child) }
        }
        collect(host)
        return rects
    }

    private static func checkRatios() throws {
        let cases: [(String, CGFloat)] = [
            ("Grid.AspectRatio.One", 1), ("Grid.AspectRatio.ThreeToTwo", 3 / 2),
            ("Grid.AspectRatio.TwoToThree", 2 / 3), ("Grid.AspectRatio.FourToThree", 4 / 3),
            ("Grid.AspectRatio.ThreeToFour", 3 / 4), ("Grid.AspectRatio.SixteenToNine", 16 / 9),
            ("Grid.AspectRatio.NineToSixteen", 9 / 16), ("1.25", 1.25), ("0.25", 0.25), ("4", 4)
        ]
        for (index, root) in cases.enumerated() {
            // Deliberately use a different value in the middle group to catch lost overrides.
            let group = cases[(index + 1) % cases.count]
            let list = try snapshot(rootRatio: root.0, groupRatio: group.0)
            guard let grid = list.grid else { throw CocoaError(.coderReadCorrupt) }
            let layout = ExtensionGridLayout(grid, sections: list.matchingSections(""))
            let frames = measure(layout, width: 228, scheme: .light, selected: "a")
            guard let first = frames["a"], let middle = frames["d"], let last = frames["f"] else {
                fatalError("Missing content with \(root.0) and \(group.0)")
            }
            // At 228 pt the outer tiles are 64 pt and 100 pt wide respectively.
            precondition(abs(first.height - 64 / root.1) <= 1 && first.size == last.size, root.0)
            precondition(abs(middle.height + 8 - 100 / group.1) <= 1, group.0)
        }
        print("PASS ratios — 7 enum cases and 3 legacy numbers at root, override and inherited positions")
    }

    private static func checkTint(_ icon: MacOSReviewedViewSession.Artwork) {
        let view = ExtensionPageIcon(artwork: icon, access: nil, cache: ExtensionPageImageCache(), size: 48)
        for scheme in [ColorScheme.light, .dark] {
            let renderer = ImageRenderer(content: view.background(Color.black).environment(\.colorScheme, scheme))
            guard let image = renderer.cgImage,
                  let center = NSBitmapImageRep(cgImage: image).colorAt(x: image.width / 2, y: image.height / 2)?
                    .usingColorSpace(.sRGB) else { fatalError("Missing icon pixels") }
            let redMinusBlue = center.redComponent - center.blueComponent
            precondition(scheme == .light ? redMinusBlue > 0.8 : redMinusBlue < -0.8,
                         "Unexpected icon color for \(scheme): \(center)")
        }
        print("PASS icon — light and dark pixels")
    }

    static func main() throws {
        try checkRatios()
        let list = try snapshot()
        guard let grid = list.grid, let dropdown = list.dropdown else { throw CocoaError(.coderReadCorrupt) }
        let options = dropdown.filterOptions { icon in
            precondition(icon.source == "circle-filled-16")
            checkTint(icon)
            return AnyView(ExtensionPageIcon(artwork: icon, access: nil, cache: ExtensionPageImageCache(), size: 18))
        }
        precondition(options.map(\.id) == ["all", "fire", "sea"])
        precondition(options[0].customIcon == nil && options[1].customIcon != nil)
        for query in ["Amber", "橙色"] {
            precondition(ResultFilterPanel.matches(options, query: query).map(\.id) == ["fire"])
        }
        let grouped = ResultFilterPanel.matches(options, query: "palette")
        precondition(grouped.map(\.id) == ["fire", "sea"])
        precondition(ResultFilterPanel.rowsHeight(options, limit: 1) == 43)
        precondition(ResultFilterPanel.rowsHeight(grouped, limit: 8) == 2 * 43 + 22)
        let many = (0..<12).map { ResultFilterOption(id: String($0), title: "Item", symbol: "", sectionTitle: String($0)) }
        precondition(ResultFilterPanel.rowsHeight(many, limit: 8) == 8 * 43)
        print("PASS dropdown — keyword search, section search, icon mapping and heading height")
        let layout = ExtensionGridLayout(grid, sections: list.matchingSections(""))
        precondition(layout.sections.map { $0.items.count } == [3, 2, 1])
        precondition(layout.sections[1].title == "Featured" && layout.sections[1].subtitle == "Two")
        func move(_ id: String, _ delta: Int, vertical: Bool = true) -> String? {
            layout.selection(id)?.moving(delta, vertical: vertical, columns: grid.columns, in: layout.sections).itemID
        }
        precondition(move("c", 1) == "e" && move("e", 1) == "f" && move("d", -1) == "a")
        precondition(move("c", 1, vertical: false) == "d" && move("f", 1) == "f")
        let filtered = ExtensionGridLayout(grid, sections: list.matchingSections("pick"))
        precondition(filtered.selection("d") != nil && filtered.selection("c") == nil)
        let empty = ExtensionGridLayout(grid, sections: list.matchingSections("not-found"))
        precondition(empty.sections.isEmpty)

        for width: CGFloat in [468, 760] {
            for scheme in [ColorScheme.light, .dark] {
                let rects = measure(layout, width: width, scheme: scheme, selected: "c")
                precondition(Set(rects.keys) == ["a", "b", "c", "d", "e", "f"])
                // Ten points on each edge, eight between columns, four inside the second group.
                let standard = (width - 20 - 16) / 3
                let large = (width - 20 - 8) / 2
                for (id, rect) in rects {
                    let grouped = id == "d" || id == "e"
                    let expectedWidth = grouped ? large - 8 : standard
                    let expectedHeight = grouped ? large * 2 / 3 - 8 : standard * 9 / 16
                    precondition(abs(rect.width - expectedWidth) <= 1 && abs(rect.height - expectedHeight) <= 1,
                                 "Unexpected content size for \(id) at \(width) pt: \(rect.size)")
                }
                precondition(rects["a"]!.maxX < rects["b"]!.minX && rects["b"]!.maxX < rects["c"]!.minX)
                precondition(rects["a"]!.maxY < rects["d"]!.minY && rects["e"]!.maxY < rects["f"]!.minY)
                let one = measure(filtered, width: width, scheme: scheme, selected: "d")
                precondition(one.count == 1 && one["d"]?.size == rects["d"]?.size)
                let none = measure(empty, width: width, scheme: scheme, selected: nil)
                precondition(none.count == 1 && none["empty"] != nil)
                print("PASS \(width) pt \(scheme) — \(rects["a"]!.size), \(rects["d"]!.size), filtered, empty")
            }
        }
    }
}

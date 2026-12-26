import JavaScriptCore
import XCTest
@testable import KeylaneCore

final class MacOSGridProjectionTests: XCTestCase {
    private typealias Snapshot = MacOSReviewedViewSession.ListSnapshot

    // Only the node shape and in-memory event handlers are provided. No guest,
    // cache, filesystem or native callbacks are installed in this context.
    private func project(_ fixture: String) throws -> Snapshot {
        let context = try XCTUnwrap(JSContext())
        let result = context.evaluateScript("""
        (() => {
          const grants = new Set();
          const handlers = new Map(), afterProjection = [];
          const bind = (name, fn) => { if (typeof fn === 'function') handlers.set(name, fn); };
          const h = (type, props, ...children) =>
            ({ type, props, children: children.flat().filter(child => child != null) });
          \(MacOSReviewedRaycastListAdapter.source)
          const frame = node => listProjection(node, "fixture", 0).list;
          \(fixture)
        })()
        """)
        XCTAssertNil(context.exception, context.exception?.toString() ?? "Grid projection failed")
        let json = try XCTUnwrap(result?.toString())
        return try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
    }

    func testDefaultsAndExplicitCaptions() throws {
        let list = try project("""
        return JSON.stringify(frame(Grid({ children: [
          Grid.Item({ id: "star", content: "★" }),
          Grid.Item({ id: "internalid", content: { color: "#111111" }, keywords: ["charcoal"] }),
          Grid.Item({ id: "blue", title: "Blue", subtitle: "Swatch",
            content: { value: { color: "#2448ff" }, tooltip: "Blue sample" } })
        ] })));
        """)
        XCTAssertTrue(list.valid)
        let grid = try XCTUnwrap(list.grid)
        XCTAssertEqual(grid.columns, 5)
        XCTAssertEqual(grid.inset, "md")
        XCTAssertEqual(grid.fit, "contain")
        XCTAssertEqual(grid.aspectRatio, 1)
        XCTAssertEqual(list.selectedID, "star")
        let star = try XCTUnwrap(list.rows.first)
        XCTAssertEqual(star.glyph, "★")
        XCTAssertEqual(star.gridTitle, "")
        XCTAssertTrue(list.matchingSections("internalid").isEmpty)
        XCTAssertEqual(list.matchingSections("charcoal").flatMap(\.rows).map(\.id), ["internalid"])
        XCTAssertEqual(list.matchingSections("blue").flatMap(\.rows).map(\.id), ["blue"])
        let blue = try XCTUnwrap(list.rows.last)
        XCTAssertEqual(blue.gridCaption, "Blue")
        XCTAssertEqual(blue.subtitle, "Swatch")
        XCTAssertEqual(blue.color, "#2448ff")
        XCTAssertEqual(blue.gridTooltip, "Blue sample")
        XCTAssertEqual(list.matchingSections("Swátch").flatMap(\.rows).map(\.id), ["blue"])
    }

    func testHiddenEmptyGroupsAndUnfilteredSelection() throws {
        let list = try project("""
        return JSON.stringify(frame(Grid({ filtering: false, selectedItemId: "night", children: [
          Grid.Section({ title: "Empty", children: [] }),
          Grid.Section({ title: "Colors", children: [
            Grid.Item({ id: "sun", content: { color: "#ffcc00" } }),
            Grid.Item({ id: "night", content: { tooltip: "Moon", value: {
              color: { light: "#ddccff", dark: "#221144" } } } })
          ] })
        ] })));
        """)
        XCTAssertTrue(list.valid)
        XCTAssertEqual(list.sections.count, 2)
        XCTAssertEqual(list.matchingSections("ignored").compactMap(\.title), ["Colors"])
        XCTAssertEqual(list.selectedID, "night")
        let row = try XCTUnwrap(list.rows.last)
        XCTAssertEqual(row.color, "#ddccff")
        XCTAssertEqual(row.darkColor, "#221144")
        XCTAssertEqual(row.gridTooltip, "Moon")
        XCTAssertEqual(row.gridCaption, "")
    }

    func testThemedArtworkOnTilesAndEmptyView() throws {
        let list = try project("""
        const icon = { source: { light: "sun.png", dark: "moon.png" },
          tintColor: { light: "#123", dark: "#abcd" }, fallback: "star-16", mask: "circle" };
        return JSON.stringify(frame(Grid({ children: [
          Grid.Item({ id: "themed", content: { value: icon, tooltip: "Sky" } }),
          Grid.Item({ id: "solid", content: { source: "star-16", tintColor: "blue" } }),
          Grid.EmptyView({ title: "Empty", icon: { fallback: "star-16", tintColor: "#fa12" } })
        ] })));
        """)
        XCTAssertTrue(list.valid)
        let icon = try XCTUnwrap(list.rows.first?.icon)
        XCTAssertEqual(icon.source, "sun.png")
        XCTAssertEqual(icon.darkSource, "moon.png")
        XCTAssertEqual(icon.tintColor, "#123")
        XCTAssertEqual(icon.darkTintColor, "#abcd")
        XCTAssertEqual(icon.mask, "circle")
        XCTAssertEqual(icon.fallback, "star-16")
        XCTAssertEqual(list.rows.first?.gridTooltip, "Sky")
        XCTAssertEqual(list.rows.last?.icon?.tintColor, "blue")
        XCTAssertEqual(list.empty?.icon?.source, "star-16")
        XCTAssertEqual(list.empty?.icon?.tintColor, "#fa12")
        for field in ["tintColor", "darkTintColor"] {
            let data = try JSONSerialization.data(withJSONObject: ["source": "star-16", field: String(repeating: "x", count: 33)])
            XCTAssertFalse(try JSONDecoder().decode(MacOSReviewedViewSession.Artwork.self, from: data).valid)
        }
    }

    func testCaptionFallbackAndMetadataBounds() throws {
        let legacy = try JSONDecoder().decode(Snapshot.Row.self, from: Data(#"{"id":"a","title":"Legacy"}"#.utf8))
        XCTAssertTrue(legacy.valid)
        XCTAssertEqual(legacy.gridCaption, "Legacy")
        for (field, limit) in [("gridTitle", 512), ("gridTooltip", 256), ("darkColor", 32)] {
            for extra in ["", "x"] {
                let value = String(repeating: "é", count: limit / 2) + extra
                let data = try JSONSerialization.data(withJSONObject: ["id": "a", "title": "Legacy", field: value])
                let row = try JSONDecoder().decode(Snapshot.Row.self, from: data)
                XCTAssertEqual(row.valid, extra.isEmpty, field)
            }
        }
    }

    func testLooseItemsKeepOrderAroundInheritedAndOverriddenSections() throws {
        let list = try project("""
        const item = id => Grid.Item({ id, content: "★" });
        return JSON.stringify(frame(Grid({ columns: 6, inset: Grid.Inset.Small,
          fit: Grid.Fit.Fill, aspectRatio: 1.25, children: [
            item("a"), item("b"),
            Grid.Section({ title: "Inherited", subtitle: "Group", children: item("c") }),
            Grid.Section({ columns: 2, aspectRatio: 0.75, children: item("d") }),
            item("e")
          ] })));
        """)
        XCTAssertTrue(list.valid)
        XCTAssertEqual(list.sections.map { $0.rows.map(\.id) }, [["a", "b"], ["c"], ["d"], ["e"]])
        let inherited = try XCTUnwrap(list.sections.first { $0.title == "Inherited" })
        XCTAssertEqual(inherited.subtitle, "Group")
        XCTAssertEqual(inherited.grid, list.grid)
        XCTAssertEqual(list.grid?.aspectRatio, 1.25)
        let overrideGrid = try XCTUnwrap(list.sections.first { $0.rows.first?.id == "d" }?.grid)
        XCTAssertEqual(overrideGrid.columns, 2)
        XCTAssertEqual(overrideGrid.aspectRatio, 0.75)
        XCTAssertEqual(overrideGrid.fit, "fill")
        XCTAssertEqual(overrideGrid.inset, "sm")
    }

    func testEmptyViewUsesOnlyVisibleActions() throws {
        let list = try project("""
        const panel = name => h("panel", { name });
        const tile = Grid.Item({ id: "one", title: "One", content: "★", actions: panel("tile") });
        const empty = Grid.EmptyView({ title: "No matches", description: "Try another filter",
          icon: {source: {light: "empty.png", dark: "empty-dark.png"}}, actions: panel("empty") });
        const render = (items, isLoading, expected) => {
          const output = listProjection(Grid({ isLoading, children: [...items, empty], actions: panel("root") }),
                                        "fixture", 0);
          if (output.activePanel?.props.name !== expected) throw new Error("Expected panel " + expected);
          return output.list;
        };
        render([], true, "root");
        render([], false, "empty");
        render([tile], false, "tile");
        handlers.get("listSelect")(undefined);
        render([tile], false, "empty");
        handlers.get("listSelect")("one");
        render([tile], false, "tile");
        return JSON.stringify(render([], false, "empty"));
        """)
        XCTAssertTrue(list.valid)
        XCTAssertNil(list.selectedID)
        XCTAssertEqual(list.empty?.title, "No matches")
        XCTAssertEqual(list.empty?.description, "Try another filter")
        XCTAssertEqual(list.empty?.icon?.darkSource, "empty-dark.png")
    }

    func testDropdownKeywordsSelectionAndPagination() throws {
        let list = try project("""
        const received = [];
        const menu = Grid.Dropdown({ defaultValue: "all", tooltip: "Filter", onChange: v => received.push(v),
          onSearchTextChange: q => received.push(q), children: [
            Grid.Dropdown.Item({ title: "All", value: "all" }),
            Grid.Dropdown.Section({ title: "Colors", children: Grid.Dropdown.Item({
              value: "fire", title: "Orange", keywords: ["amber", "橙色"], icon: "star-16" }) })
          ] });
        const node = Grid({ searchBarAccessory: menu, children: Grid.Item({ id: "one", content: "★" }),
          pagination: { hasMore: true, pageSize: 12, onLoadMore: () => received.push("more") } });
        if (frame(node).dropdown.value !== "all") throw new Error("Incorrect default");
        handlers.get("listDropdownQuery")("amber");
        handlers.get("listDropdown")("fire");
        handlers.get("listMore")();
        if (received.join(",") !== "amber,fire,more") throw new Error("Incorrect callback order");
        return JSON.stringify(frame(node));
        """)
        XCTAssertTrue(list.valid)
        let dropdown = try XCTUnwrap(list.dropdown)
        XCTAssertEqual(dropdown.value, "fire")
        XCTAssertEqual(dropdown.sections.last?.title, "Colors")
        XCTAssertEqual(dropdown.options.last?.keywords, ["amber", "橙色"])
        XCTAssertEqual(dropdown.options.last?.icon?.source, "star-16")
        XCTAssertEqual(dropdown.observesQuery, true)
        XCTAssertEqual(dropdown.filtering, false)
        XCTAssertTrue(list.hasMore)
        XCTAssertEqual(list.pageSize, 12)
    }

    func testDropdownKeywordBounds() throws {
        for (keywords, valid) in [("Array(12).fill('x'.repeat(128))", true),
                                  ("Array(13).fill('x')", false), ("['x'.repeat(129)]", false)] {
            let list = try project("""
            const option = Grid.Dropdown.Item({title: "Red", value: "r", keywords: \(keywords)});
            return JSON.stringify(frame(Grid({ searchBarAccessory: Grid.Dropdown({children:option}) })));
            """)
            XCTAssertEqual(list.valid, valid)
        }
    }

    func testEnumLiteralsBecomeNumbersBeforeHostDecoding() throws {
        let cases: [(String, String, Double)] = [
            ("One", "1", 1), ("ThreeToTwo", "3/2", 3 / 2), ("TwoToThree", "2/3", 2 / 3),
            ("FourToThree", "4/3", 4 / 3), ("ThreeToFour", "3/4", 3 / 4),
            ("SixteenToNine", "16/9", 16 / 9), ("NineToSixteen", "9/16", 9 / 16),
        ]
        for (name, literal, expected) in cases {
            let list = try project("""
            const ratio = Grid.AspectRatio.\(name);
            if (ratio !== "\(literal)") throw new Error("Incorrect enum: \(name)");
            const section = (id, aspectRatio) => Grid.Section({ aspectRatio, children: Grid.Item({ id, content: id }) });
            const list = frame(Grid({ aspectRatio: ratio, children: [
              section("inherited"), section("explicit", ratio), section("override", "3/4")
            ] }));
            for (const layout of [list.grid, ...list.sections.map(s => s.grid)]) {
              if (typeof layout.aspectRatio !== "number") throw new Error("Expected numeric ratio: \(name)");
            }
            return JSON.stringify(list);
            """)
            XCTAssertTrue(list.valid, name)
            XCTAssertEqual(try XCTUnwrap(list.grid).aspectRatio, expected, accuracy: 1e-12, name)
            XCTAssertEqual(list.sections.count, 3)
            for section in list.sections {
                let target = section.rows.first?.id == "override" ? 0.75 : expected
                XCTAssertEqual(try XCTUnwrap(section.grid).aspectRatio, target, accuracy: 1e-12, name)
            }
        }
    }

    func testInvalidRootAndSectionRatiosAreRejected() throws {
        for value in ["'5/4'", "'1.5'", "false", "null", "{}", "[]", "0.24", "4.01"] {
            for atRoot in [true, false] {
                let fixture = """
                const item = Grid.Item({ id: "a", content: "A" });
                const section = Grid.Section({ aspectRatio: \(atRoot ? "1" : value), children: item });
                return JSON.stringify(frame(Grid({ aspectRatio: \(atRoot ? value : "1"), children: section })));
                """
                do {
                    let list = try project(fixture)
                    XCTAssertFalse(list.valid, "Accepted \(value) at \(atRoot ? "root" : "section")")
                } catch DecodingError.typeMismatch(_, let context) {
                    XCTAssertEqual(context.codingPath.last?.stringValue, "aspectRatio")
                } catch DecodingError.valueNotFound(_, let context) {
                    XCTAssertEqual(context.codingPath.last?.stringValue, "aspectRatio")
                } catch DecodingError.dataCorrupted(let context) {
                    XCTAssertEqual(context.codingPath.last?.stringValue, "aspectRatio")
                }
            }
        }
    }
}

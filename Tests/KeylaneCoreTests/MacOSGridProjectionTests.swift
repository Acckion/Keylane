import JavaScriptCore
import XCTest
@testable import KeylaneCore

final class MacOSGridProjectionTests: XCTestCase {
    private typealias Snapshot = MacOSReviewedViewSession.ListSnapshot

    // Only supply the renderer's node shape and inert event registration. No guest,
    // cache, filesystem or native callbacks are installed in this context.
    private func project(_ fixture: String) throws -> Snapshot {
        let context = try XCTUnwrap(JSContext())
        let result = context.evaluateScript("""
        (() => {
          const grants = new Set();
          const bind = () => {};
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

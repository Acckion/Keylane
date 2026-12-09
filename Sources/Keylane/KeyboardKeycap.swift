import SwiftUI
import KeylaneCore

struct Keycap: View {
    static let side: CGFloat = 18
    let text: String
    @Environment(\.colorSchemeContrast) private var contrast
    private var sideBadge: String? {
        guard text.count == 2, let first = text.first, first == "L" || first == "R",
              let last = text.last, "⌘⌥⌃⇧".contains(last) else { return nil }
        return String(first)
    }
    private var symbol: String? {
        let value = sideBadge == nil ? text : String(text.dropFirst())
        switch value.lowercased() {
        case "⌃", "control": return "control"
        case "⌥", "option": return "option"
        case "⌘", "command": return "command"
        case "⇧", "shift": return "shift"
        case "space", "空格": return "space"
        case "↩", "return": return "return"
        case "esc", "escape": return "escape"
        case "⌫", "delete": return "delete.left"
        case "⇥", "tab": return "arrow.right.to.line"
        case "caps lock": return "capslock"
        case "hyper key": return "sparkle"
        case "←": return "arrow.left"
        case "→", "›": return "arrow.right"
        case "↑": return "arrow.up"
        case "↓": return "arrow.down"
        default: return nil
        }
    }
    var body: some View {
        Group {
            if let symbol {
                HStack(spacing: 1.5) {
                    if let sideBadge { Text(sideBadge).font(.system(size: 7, weight: .semibold, design: .monospaced)) }
                    Image(systemName: symbol).symbolRenderingMode(.monochrome).font(.system(size: 9.5, weight: .medium))
                }
            }
            else { Text(text).fontDesign(.monospaced) }
        }.font(.system(size: 10, weight: .medium)).foregroundStyle(Color.primary.opacity(contrast == .increased ? 1 : 0.78))
            .frame(width: sideBadge == nil ? Self.side : Self.side + 5, height: Self.side)
            .overlay(RoundedRectangle(cornerRadius: 4.5).strokeBorder(.primary.opacity(contrast == .increased ? 0.65 : 0.34), lineWidth: 1))
            .accessibilityLabel(text)
    }
}
struct Keycaps: View {
    let keys: [String]
    var maximumPerRow: Int? = nil
    @AppStorage("hyperkey") private var hyperEnabled = false
    @AppStorage("hyperIncludesShift") private var includesShift = true
    @AppStorage("replaceHyperKeycaps") private var replacesHyperKeycaps = false

    private var visibleKeys: [String] {
        guard hyperEnabled, replacesHyperKeycaps else { return keys }
        let modifiers: Set<String> = ["⌃", "⌥", "⇧", "⌘"]
        let leading = keys.prefix(while: modifiers.contains)
        let combination: Set<String> = includesShift ? modifiers : ["⌃", "⌥", "⌘"]
        guard leading.count == combination.count, Set(leading) == combination else { return keys }
        return ["Hyper Key"] + keys.dropFirst(leading.count)
    }

    var body: some View {
        let visible = visibleKeys
        let strideLength = max(1, maximumPerRow ?? visible.count)
        let rows = Array(stride(from: 0, to: visible.count, by: strideLength))
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(rows, id: \.self) { start in
                HStack(spacing: 3) {
                    ForEach(start..<min(start + strideLength, visible.count), id: \.self) { index in
                        Keycap(text: visible[index])
                    }
                }
            }
        }
        .fixedSize().accessibilityElement(children: .ignore).accessibilityLabel(visible.joined(separator: " + "))
    }
}

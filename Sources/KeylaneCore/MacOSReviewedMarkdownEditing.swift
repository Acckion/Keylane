import Foundation

package enum MacOSReviewedMarkdownEditing {
    package enum Style { case bold, italic }

    /// Insert literal Markdown without losing the original selection. A zero
    /// length selection places the insertion point between the markers.
    package static func wrap(_ value: String, selection: NSRange, style: Style) -> (text: String, selection: NSRange)? {
        let marker = style == .bold ? "**" : "*"
        guard value.utf8.count + marker.utf8.count * 2 <= 4096,
              selection.location >= 0, selection.length >= 0,
              selection.location <= value.utf16.count,
              selection.length <= value.utf16.count - selection.location else { return nil }
        let end = selection.location + selection.length
        let boundaries = value.utf16
        guard let lower = String.Index(boundaries.index(boundaries.startIndex, offsetBy: selection.location), within: value),
              let upper = String.Index(boundaries.index(boundaries.startIndex, offsetBy: end), within: value),
              (lower == value.endIndex || value.indices.contains(lower)),
              (upper == value.endIndex || value.indices.contains(upper)) else { return nil }
        let range = lower..<upper
        var result = value
        result.replaceSubrange(range, with: marker + String(value[range]) + marker)
        return (result, NSRange(location: selection.location + marker.utf16.count, length: selection.length))
    }
}

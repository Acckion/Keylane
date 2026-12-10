import Foundation

/// An exact text/caret receipt for a replacement in a single native control.
/// The caller separately binds the application and accessibility element.
package struct MacOSVerifiedTextPaste: Sendable {
    private let baseline: String
    private let selection: NSRange
    private let expected: String
    private let expectedCaret: Int

    package init?(baseline: String, location: Int, length: Int, replacement: String) {
        guard !replacement.isEmpty, baseline.utf8.count <= 64 * 1024,
              replacement.utf8.count <= 16 * 1024 else { return nil }
        let selection = NSRange(location: location, length: length)
        // AX exposes UTF-16 positions. Reject invalid String boundaries rather
        // than replacing part of a scalar or composing character.
        guard let range = Self.exactRange(in: baseline, location: location, length: length),
              !baseline[range].utf16.elementsEqual(replacement.utf16) else { return nil }
        self.baseline = baseline
        self.selection = selection
        var result = baseline
        result.replaceSubrange(range, with: replacement)
        expected = result
        expectedCaret = location + replacement.utf16.count
    }

    package static let selectionCapability = "desktop.selection.transform"

    package static func selectedText(in text: String, location: Int, length: Int) -> String? {
        guard text.utf8.count <= 64 * 1024, length > 0,
              let range = exactRange(in: text, location: location, length: length),
              text[range].utf8.count <= 4096 else { return nil }
        return String(text[range])
    }

    private static func exactRange(in text: String, location: Int, length: Int) -> Range<String.Index>? {
        let units = text.utf16
        guard location >= 0, length >= 0, location <= units.count, length <= units.count - location else { return nil }
        let start = units.index(units.startIndex, offsetBy: location)
        let end = units.index(start, offsetBy: length)
        guard let lower = String.Index(start, within: text), let upper = String.Index(end, within: text),
              text[lower..<upper].utf16.count == length else { return nil }
        return lower..<upper
    }

    package func matchesBefore(text: String, location: Int, length: Int) -> Bool {
        selection.location == location && selection.length == length && baseline.utf16.elementsEqual(text.utf16)
    }

    package func matchesAfter(text: String, location: Int, length: Int) -> Bool {
        location == expectedCaret && length == 0 && expected.utf16.elementsEqual(text.utf16)
    }
}

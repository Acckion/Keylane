import Foundation

/// A no-view invocation can transform one current, public text snapshot.
/// It never returns a file token, HTML, or a historical clipboard item.
package struct MacOSClipboardTextTransform {
    package static let capability = "clipboard.text.read"
    private var generation: Int?
    package private(set) var hasRead = false

    package init() {}

    package mutating func read(_ text: String?, generation: Int, isPrivate: Bool) -> Data? {
        guard !hasRead else { return nil }
        hasRead = true
        guard !isPrivate else { return nil }
        guard let text, !text.isEmpty else { return Data("{}".utf8) }
        guard text.utf8.count <= 4096, let data = try? JSONEncoder().encode(["text": text]), data.count <= 8192 else {
            return nil
        }
        self.generation = generation
        return data
    }

    package mutating func consumeCopy(_ action: MacOSReviewedDesktopAction, generation: Int) -> Bool {
        // A rejected write is not a retry against newer clipboard contents.
        defer { self.generation = nil }
        return self.generation == generation && action.kind == .copy && action.text != nil
            && action.html == nil && action.target == nil
    }
}

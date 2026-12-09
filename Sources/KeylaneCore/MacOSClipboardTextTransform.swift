import Foundation

/// A foreground no-view transform can take one bounded text snapshot and
/// commit one plain-text write. An empty or denied source permits fallback.
package struct MacOSClipboardTextTransform {
    package static let capability = "clipboard.text.read"

    package enum Source: Hashable, Sendable {
        case clipboard, selection
    }

    private var attempted: Set<Source> = []
    private var pending: Source?
    private var snapshot: (generation: Int, source: Source)?
    private var committed = false

    package init() {}

    static func applies(to grants: Set<String>) -> Bool {
        grants.contains(capability) || grants.contains(MacOSVerifiedTextPaste.selectionCapability)
    }

    package mutating func begin(_ source: Source) -> Bool {
        guard !committed, snapshot == nil, pending == nil, attempted.insert(source).inserted else { return false }
        pending = source
        return true
    }

    package mutating func finish(_ source: Source, text: String?, generation: Int) -> Data? {
        guard pending == source else { return nil }
        pending = nil
        guard let text, !text.isEmpty else { return source == .clipboard ? Data("{}".utf8) : nil }
        guard text.utf8.count <= 4096, !text.utf8.contains(0) else { return nil }
        let data = switch source {
        case .clipboard: try? JSONEncoder().encode(["text": text])
        case .selection: try? JSONEncoder().encode(text)
        }
        guard let data, data.count <= 8192 else { return nil }
        snapshot = (generation, source)
        return data
    }

    package var started: Bool { !attempted.isEmpty }

    package mutating func consumeWrite(_ action: MacOSReviewedDesktopAction, generation: Int) -> Source? {
        guard !committed else { return nil }
        committed = true
        guard let snapshot, snapshot.generation == generation, Self.isPlainWrite(action) else { return nil }
        return snapshot.source
    }

    static func isPlainWrite(_ action: MacOSReviewedDesktopAction) -> Bool {
        (action.kind == .copy || action.kind == .paste) && action.valid
            && action.text.map { !$0.isEmpty && !$0.utf8.contains(0) } == true
            && action.html == nil && action.target == nil
    }

    static func source(of interaction: MacOSReviewedDesktopAction.Interaction) -> Source? {
        switch interaction {
        case .query(.clipboardText, nil): .clipboard
        case .query(.transformSelection, nil): .selection
        default: nil
        }
    }

    static func containsText(_ data: Data, from source: Source) -> Bool {
        let decoder = JSONDecoder()
        let text = switch source {
        case .clipboard: (try? decoder.decode([String: String].self, from: data))?["text"]
        case .selection: try? decoder.decode(String.self, from: data)
        }
        return text.map { !$0.isEmpty && $0.utf8.count <= 4096 && !$0.utf8.contains(0) } ?? false
    }
}

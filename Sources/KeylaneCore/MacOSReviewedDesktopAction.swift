import Foundation

package struct MacOSReviewedDesktopAction: Decodable, Sendable {
    package enum Kind: String, Decodable, Sendable { case copy, paste, clear, open, openWith, browser, reveal, preview, trash }
    package let kind: Kind
    package let target: String?
    package let text: String?
    package let application: String?
    package let html: String?
    package let concealed: Bool?

    var capability: String {
        switch kind {
        case .copy: "clipboard.write"
        case .paste: "clipboard.paste"
        case .clear: "clipboard.clear"
        case .browser: "desktop.web.open"
        case .open, .openWith, .reveal, .preview: "files.selection.open"
        case .trash: "files.selection.trash"
        }
    }

    static let capabilities: Set<String> = [
        "clipboard.paste", "clipboard.clear", "desktop.web.open", "files.selection.open", "files.selection.trash"
    ]

    package enum Query: String, Sendable {
        case clipboard, selectedText, selectedFinderItems, frontmostApplication, applications, defaultApplication, readFile, activeWindow, visibleWindows
        var capability: String {
            switch self {
            case .clipboard: "clipboard.read"
            case .readFile: "files.selection.read"
            case .selectedFinderItems: "desktop.finder.selection"
            case .selectedText: "desktop.selection.read"
            case .activeWindow: "desktop.windows.active.read"
            case .visibleWindows: "desktop.windows.visible.read"
            default: "desktop.applications.read"
            }
        }
        package var readsWindows: Bool { self == .activeWindow || self == .visibleWindows }
        var requiresFile: Bool { self == .defaultApplication || self == .readFile }
        var acceptsFile: Bool { requiresFile || self == .applications }
    }

    package enum Interaction: Sendable {
        case clipboardHistory(Int)
        case trash([String])
        case operation(MacOSReviewedDesktopAction)
        case query(Query, String?)
        case setWindowBounds(MacOSReviewedWindowChange)
        case browserTabs
        case browserText(MacOSReviewedBrowserSession.Read)

        package static let noViewCapabilities: Set<String> = ["clipboard.write", "clipboard.paste", "clipboard.clear",
            "clipboard.read", "desktop.web.open", "files.selection.open", "desktop.applications.read",
            "desktop.selection.read", "desktop.finder.selection", "clipboard.history.read", "files.selection.trash",
            Query.activeWindow.capability, Query.visibleWindows.capability, MacOSReviewedWindowChange.capability,
            MacOSReviewedBrowserSession.tabsCapability, MacOSReviewedBrowserSession.contentCapability]

        init?(method: String?, payload: String?) {
            guard let payload else { return nil }
            switch method {
            case "clipboardHistory":
                guard payload.utf8.count == 1, let offset = Int(payload), (1...5).contains(offset) else { return nil }
                self = .clipboardHistory(offset)
            case "trash":
                guard payload.utf8.count <= 512,
                      let tokens = try? JSONDecoder().decode([String].self, from: Data(payload.utf8)),
                      (1...8).contains(tokens.count), Set(tokens).count == tokens.count,
                      tokens.allSatisfy(MacOSReviewedFileSelection.isToken) else { return nil }
                self = .trash(tokens)
            case "operation":
                guard payload.utf8.count <= 16 * 1024,
                      let action = try? JSONDecoder().decode(MacOSReviewedDesktopAction.self, from: Data(payload.utf8)),
                      action.valid, [.copy, .paste, .clear, .open, .openWith, .browser, .reveal, .preview].contains(action.kind) else { return nil }
                self = .operation(action)
            case "browserTabs":
                guard payload == "{}" else { return nil }
                self = .browserTabs
            case "browserText":
                guard payload.utf8.count <= 256,
                      let request = try? JSONDecoder().decode(MacOSReviewedBrowserSession.Read.self, from: Data(payload.utf8))
                else { return nil }
                self = .browserText(request)
            case "setWindowBounds":
                guard payload.utf8.count <= 512,
                      let change = try? JSONDecoder().decode(MacOSReviewedWindowChange.self, from: Data(payload.utf8)) else { return nil }
                self = .setWindowBounds(change)
            case "query":
                let parts = payload.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                guard let name = parts.first, let query = Query(rawValue: String(name)), query != .readFile else { return nil }
                let token = parts.count == 2 ? String(parts[1]) : nil
                guard (!query.requiresFile || token != nil), (query.acceptsFile || token == nil),
                      token.map(MacOSReviewedFileSelection.isToken) ?? true else { return nil }
                self = .query(query, token)
            default: return nil
            }
        }

        var capability: String {
            switch self {
            case .clipboardHistory: "clipboard.history.read"
            case .trash: "files.selection.trash"
            case .operation(let action): action.capability
            case .query(let query, _): query.capability
            case .setWindowBounds: MacOSReviewedWindowChange.capability
            case .browserTabs: MacOSReviewedBrowserSession.tabsCapability
            case .browserText: MacOSReviewedBrowserSession.contentCapability
            }
        }
    }

    static let queryCapabilities: Set<String> = ["clipboard.read", "desktop.selection.read", "desktop.applications.read", "desktop.finder.selection", "files.selection.read", "clipboard.history.read", Query.activeWindow.capability, Query.visibleWindows.capability, MacOSReviewedWindowChange.capability,
            MacOSReviewedBrowserSession.tabsCapability, MacOSReviewedBrowserSession.contentCapability]

    var valid: Bool {
        if let application {
            guard kind == .open, !application.isEmpty, application.utf8.count <= 256,
                  application.utf8.allSatisfy({ (45...46).contains($0) || (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) })
            else { return false }
        }
        if kind == .paste || kind == .copy {
            if let target { return text == nil && html == nil && MacOSReviewedFileSelection.isToken(target) }
            return (text != nil || html != nil) && (text?.utf8.count ?? 0) <= 4096 && (html?.utf8.count ?? 0) <= 4096
        }
        guard text == nil, html == nil, concealed == nil else { return false }
        if kind == .clear { return target == nil }
        guard let target else { return false }
        if kind == .browser { return MacOSReviewedViewSession.ArtworkAccess.webLink(target) != nil }
        return MacOSReviewedFileSelection.isToken(target)
    }
}

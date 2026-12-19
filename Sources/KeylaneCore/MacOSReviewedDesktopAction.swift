import Foundation

package struct MacOSReviewedDesktopAction: Decodable, Sendable {
    package enum Kind: String, Decodable, Sendable { case copy, paste, clear, open, openWith, browser, reveal, preview, trash }
    package let kind: Kind
    package let target: String?
    package let text: String?
    package let application: String?
    package let html: String?
    package let concealed: Bool?
    package let copyAction: Bool?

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
        case clipboard, clipboardText, selectedText, transformSelection, selectedFinderItems, frontmostApplication, applications, defaultApplication, readFile, activeWindow, visibleWindows
        var capability: String {
            switch self {
            case .clipboard: "clipboard.read"
            case .clipboardText: MacOSClipboardTextTransform.capability
            case .readFile: "files.selection.read"
            case .selectedFinderItems: "desktop.finder.selection"
            case .selectedText: "desktop.selection.read"
            case .transformSelection: MacOSVerifiedTextPaste.selectionCapability
            case .activeWindow: "desktop.windows.active.read"
            case .visibleWindows: "desktop.windows.visible.read"
            default: "desktop.applications.read"
            }
        }
        package var readsWindows: Bool { self == .activeWindow || self == .visibleWindows }
        var requiresFile: Bool { self == .defaultApplication || self == .readFile }
        var acceptsFile: Bool { requiresFile || self == .applications }
    }

    package enum Creation: Sendable {
        case quicklink(name: String?, link: String, applicationID: String?)
        case snippet(name: String?, text: String, keyword: String?)
        case mcpServer(MCPServerDeclaration)

        static let quicklinkCapability = "launcher.quicklink.draft"
        static let snippetCapability = "launcher.snippet.draft"
        static let mcpCapability = "launcher.mcp.draft"
        static let capabilities: Set<String> = [quicklinkCapability, snippetCapability, mcpCapability]

        package struct MCPServerDeclaration: Codable, Equatable, Sendable {
            package let name: String
            package let description: String?
            package let endpoint: URL

            fileprivate init?(payload: Data) {
                guard payload.count <= 8192,
                      let fields = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
                      Set(fields.keys).isSubset(of: ["name", "description", "transport", "url"]),
                      let rawName = fields["name"] as? String,
                      fields["transport"] as? String == "sse",
                      let rawURL = fields["url"] as? String,
                      rawURL.utf8.count <= 2048,
                      !rawURL.unicodeScalars.contains(where: CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains),
                      let components = URLComponents(string: rawURL), components.scheme?.lowercased() == "https",
                      let host = components.host, !host.isEmpty, components.user == nil, components.password == nil,
                      components.query == nil, components.fragment == nil,
                      let endpoint = components.url else { return nil }
                let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, Creation.validName(rawName) else { return nil }
                let description: String?
                if let supplied = fields["description"] {
                    guard let text = supplied as? String, text.utf8.count <= 1024,
                          !text.utf8.contains(0) else { return nil }
                    description = text
                } else {
                    description = nil
                }
                self.name = name
                self.description = description
                self.endpoint = endpoint
            }
        }

        private struct QuicklinkFields: Decodable {
            let name: String?
            let link: String
            let applicationID: String?
        }

        private struct SnippetFields: Decodable {
            let name: String?
            let text: String
            let keyword: String?
        }

        fileprivate init?(method: String, payload: String) {
            let data = Data(payload.utf8)
            let decoder = JSONDecoder()
            switch method {
            case "createQuicklink":
                guard data.count <= 12 * 1024, let fields = try? decoder.decode(QuicklinkFields.self, from: data),
                      (1...4096).contains(fields.link.utf8.count), Self.ordinaryLine(fields.link),
                      Self.validName(fields.name), fields.applicationID.map(Self.validApplicationID) ?? true else { return nil }
                self = .quicklink(name: fields.name, link: fields.link, applicationID: fields.applicationID)
            case "createSnippet":
                // Keep the payload within the bounded view protocol. The native
                // editor can still accept its usual larger input after opening.
                guard data.count <= 16 * 1024, let fields = try? decoder.decode(SnippetFields.self, from: data),
                      (1...8192).contains(fields.text.utf8.count), !fields.text.utf8.contains(0),
                      Self.validName(fields.name), fields.keyword.map(Snippet.validKeyword) ?? true else { return nil }
                self = .snippet(name: fields.name, text: fields.text, keyword: fields.keyword)
            case "installMCPServer":
                guard let declaration = MCPServerDeclaration(payload: data) else { return nil }
                self = .mcpServer(declaration)
            default: return nil
            }
        }

        private static func validName(_ value: String?) -> Bool {
            guard let value else { return true }
            return value.utf8.count <= 256 && ordinaryLine(value)
        }

        private static func ordinaryLine(_ value: String) -> Bool {
            value.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
        }

        private static func validApplicationID(_ value: String) -> Bool {
            (1...256).contains(value.utf8.count) && value.utf8.allSatisfy {
                $0 == 45 || $0 == 46 || (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
            }
        }

        var capability: String {
            switch self {
            case .quicklink: Self.quicklinkCapability
            case .snippet: Self.snippetCapability
            case .mcpServer: Self.mcpCapability
            }
        }
    }

    package enum Interaction: Sendable {
        case clipboardHistory(Int)
        case trash([String])
        case operation(MacOSReviewedDesktopAction)
        case query(Query, String?)
        case setWindowBounds(MacOSReviewedWindowChange)
        case browserTabs
        case browserText(MacOSReviewedBrowserSession.Read)
        case creation(Creation)
        case launchApplication(String, with: String?)
        case oauthAuthorize(MacOSOAuthRequest)

        package static let noViewCapabilities: Set<String> = ["clipboard.write", "clipboard.paste", "clipboard.clear",
            "clipboard.read", MacOSClipboardTextTransform.capability, "desktop.web.open", "files.selection.open", "desktop.applications.read",
            "desktop.selection.read", MacOSVerifiedTextPaste.selectionCapability, "desktop.finder.selection", "clipboard.history.read", "files.selection.trash",
            Query.activeWindow.capability, Query.visibleWindows.capability, MacOSReviewedWindowChange.capability,
            MacOSReviewedBrowserSession.tabsCapability, MacOSReviewedBrowserSession.contentCapability]

        static func isApplicationPath(_ path: String) -> Bool {
            guard path.utf8.count <= 1024, path.hasSuffix(".app"), !path.contains("\\"),
                  !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  path.hasPrefix("/Applications/") || path.hasPrefix("/System/Applications/") ||
                    path.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.path + "/Applications/") else { return false }
            return path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
        }

        init?(method: String?, payload: String?) {
            guard let payload else { return nil }
            switch method {
            #if KEYLANE_LOCAL_STORE_TEST
            case "launchApplication":
                guard payload.utf8.count <= 4096,
                      let paths = try? JSONDecoder().decode([String].self, from: Data(payload.utf8)),
                      (1...2).contains(paths.count), Set(paths).count == paths.count,
                      paths.allSatisfy(Self.isApplicationPath) else { return nil }
                self = .launchApplication(paths[0], with: paths.count == 2 ? paths[1] : nil)
            #endif
            case "oauthAuthorize":
                guard let request = try? MacOSOAuthRequest(payload) else { return nil }
                self = .oauthAuthorize(request)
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
            case "createQuicklink", "createSnippet", "installMCPServer":
                guard let method, let draft = Creation(method: method, payload: payload) else { return nil }
                self = .creation(draft)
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
            case .launchApplication: "desktop.applications.launch"
            case .oauthAuthorize: "oauth.authorize"
            case .creation(let draft): draft.capability
            }
        }
    }

    static let queryCapabilities: Set<String> = ["clipboard.read", "desktop.selection.read", "desktop.applications.read", "desktop.finder.selection", "files.selection.read", "clipboard.history.read", Query.activeWindow.capability, Query.visibleWindows.capability, MacOSReviewedWindowChange.capability,
            MacOSReviewedBrowserSession.tabsCapability, MacOSReviewedBrowserSession.contentCapability]

    var valid: Bool {
        guard copyAction == nil || (copyAction == true && kind == .copy) else { return false }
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

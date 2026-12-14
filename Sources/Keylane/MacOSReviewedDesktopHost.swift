import AppKit
import ApplicationServices
import KeylaneCore
import os

extension Delegate {
    @MainActor func authorizeExtension(_ request: MacOSOAuthRequest, title: String,
                                       current: () -> Bool, confirm: (NSAlert) async -> Bool) async -> Data? {
        guard current(), let window, !authorizingExtension, window.isKeyWindow, let host = request.url.host(percentEncoded: true) else { return nil }
        authorizingExtension = true
        defer { authorizingExtension = false }
        let alert = NSAlert()
        alert.messageText = "允许扩展打开浏览器登录？"
        let origin = "https://" + host + (request.url.port.map { ":\($0)" } ?? "")
        alert.informativeText = "登录网站：\(origin)\n来源：\(title)\n登录成功后，此扩展会收到授权码。"
        alert.addButton(withTitle: "继续").keyEquivalent = ""
        let cancel = alert.addButton(withTitle: "取消")
        cancel.keyEquivalent = "\u{1b}"
        alert.window.defaultButtonCell = cancel.cell as? NSButtonCell
        guard await confirm(alert), current() else { return nil }
        extensionDesktopFocusHolds += 1
        defer {
            extensionDesktopFocusHolds -= 1
            if current(), window.isVisible {
                NSApp.activate()
                window.makeKeyAndOrderFront(nil)
            }
        }
        do {
            let callback = try await MacOSOAuthBrowser.authorize(url: request.url,
                callbackScheme: request.callbackScheme, anchor: window)
            guard current() else { return nil }
            return try JSONEncoder().encode(request.validate(callback))
        } catch { return nil }
    }

    @MainActor func noViewDesktopScope(title: String) -> MacOSNoViewCapabilities.Desktop {
        let scope = extensionNavigationScope()
        let target = previousApplication
        var selection = MacOSReviewedFileSelection()
        var textTransform = MacOSClipboardTextTransform()
        var transformSelection: SnippetTextTarget.Position?
        let windows = SystemNavigation.ReviewedWindowScope()
        let browser = MacOSReviewedBrowserSession() // No installed connector in this build.
        let owner = FilePresentationOwner.extensionActivation(UUID())
        return { [weak self] interaction, current in
            guard let self, scope(), current(), !Task.isCancelled else { return nil }
            switch interaction {
            case .creation: return nil
            case .oauthAuthorize(let request):
                guard let window = self.window else { return nil }
                return await self.authorizeExtension(request, title: title,
                    current: { scope() && current() && !Task.isCancelled },
                    confirm: { await self.confirmNoViewDesktop($0, window: window) })
            case .query(let query, let token):
                if query == .clipboardText {
                    guard token == nil, textTransform.begin(.clipboard) else { return nil }
                    let board = NSPasteboard.general
                    let generation = board.changeCount
                    guard !self.extensionClipboardIsPrivate(board) else {
                        _ = textTransform.finish(.clipboard, text: nil, generation: generation)
                        return nil
                    }
                    let text = board.string(forType: .string)
                    guard current(), scope(), board.changeCount == generation else {
                        _ = textTransform.finish(.clipboard, text: nil, generation: generation)
                        return nil
                    }
                    return textTransform.finish(.clipboard, text: text, generation: generation)
                }
                if query == .transformSelection {
                    guard token == nil, textTransform.begin(.selection) else { return nil }
                    let board = NSPasteboard.general
                    let generation = board.changeCount
                    guard let target, let original = SnippetTextTarget.position(in: target),
                          let text = MacOSVerifiedTextPaste.selectedText(in: original.text, location: original.range.location,
                                                                         length: original.range.length),
                          current(), scope(), board.changeCount == generation else {
                        return textTransform.finish(.selection, text: nil, generation: generation)
                    }
                    guard let response = textTransform.finish(.selection, text: text, generation: generation) else { return nil }
                    transformSelection = original
                    return response
                }
                if query.readsWindows, token == nil {
                    guard let window = self.window, window.isVisible else { return nil }
                    return await self.extensionDesktopWindows(query, target: target, scope: windows) {
                        current() && scope() && window.isVisible
                    }
                }
                let file = token.flatMap { selection.resolve(token: $0) }
                guard token == nil || file != nil else { return nil }
                return self.extensionDesktopQuery(query, url: file, target: target, selection: &selection)
            case .operation(let action):
                let overwriteGeneration: Int?
                let expectedSelection: SnippetTextTarget.Position?
                if [.copy, .paste].contains(action.kind), textTransform.started {
                    let generation = NSPasteboard.general.changeCount
                    guard let source = textTransform.consumeWrite(action, generation: generation) else { return nil }
                    if source == .selection {
                        guard let transformSelection else { return nil }
                        expectedSelection = transformSelection
                    } else {
                        expectedSelection = nil
                    }
                    overwriteGeneration = generation
                } else {
                    overwriteGeneration = nil
                    expectedSelection = nil
                }
                let url = action.target.flatMap { action.kind == .browser ? URL(string: $0) : selection.resolve(token: $0) }
                guard action.target == nil || url != nil else { return nil }
                if [.openWith, .preview].contains(action.kind) {
                    guard let window = self.window, window.isKeyWindow, window.isVisible, window.attachedSheet == nil,
                          let token = action.target, let url else { return nil }
                    return await self.extensionSelectedFilePresentation(action.kind, url: url, owner: owner) {
                        current() && scope() && window.isVisible && selection.resolve(token: token) == url
                    }
                }
                return await self.extensionDesktopOperation(action, url: url, target: target,
                    expectedSelection: expectedSelection, expectedClipboardGeneration: overwriteGeneration) {
                    guard current(), scope() else { return false }
                    if action.kind == .paste, let token = action.target { return selection.resolve(token: token) == url }
                    return true
                }
            case .launchApplication: return nil
            case .browserTabs, .browserText:
                guard let window = self.window, window.isVisible else { return nil }
                return await self.extensionDesktopBrowser(interaction, session: browser, lease: current) {
                    scope() && window.isVisible
                }
            case .setWindowBounds(let change):
                guard let window = self.window, window.isVisible else { return nil }
                return await self.extensionDesktopWindowChange(change, target: target, scope: windows, lease: current) {
                    scope() && window.isVisible
                }
            case .clipboardHistory, .trash:
                guard let window = self.window, window.isVisible else { return nil }
                return await self.extensionDesktopConsent(interaction, title: title,
                    resolveFile: { selection.resolve(token: $0) },
                    issueHistoryFile: { url in Self.issueExtensionHistoryFile(url, selection: &selection) },
                    confirm: { await self.confirmNoViewDesktop($0, window: window) },
                    current: { current() && scope() && window.isVisible && !Task.isCancelled })
            }
        }
    }

    @MainActor private func confirmNoViewDesktop(_ alert: NSAlert, window: NSWindow) async -> Bool {
        guard window.isVisible, window.attachedSheet == nil, !Task.isCancelled else { return false }
        let sheet = alert.window
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: false); return }
                alert.beginSheetModal(for: window) { continuation.resume(returning: $0 == .alertFirstButtonReturn) }
            }
        } onCancel: {
            Task { @MainActor in
                if sheet.sheetParent === window { window.endSheet(sheet, returnCode: .cancel) }
            }
        }
    }

    @MainActor static func issueExtensionHistoryFile(_ url: URL, selection: inout MacOSReviewedFileSelection) -> String? {
        guard let reference = selection.replace(field: "clipboard-history", picks: [url])?.first,
              selection.resolve(token: reference.token) == url else { return nil }
        return reference.token
    }

    @MainActor func extensionDesktopConsent(_ action: MacOSReviewedDesktopAction.Interaction, title: String,
        resolveFile: (String) -> URL?, issueHistoryFile: (URL) -> String?, confirm: (NSAlert) async -> Bool, current: () -> Bool) async -> Data? {
        guard current() else { return nil }
        let alert = NSAlert()
        let result: [String: String]
        switch action {
        case .clipboardHistory(let offset):
            guard model.clipboard.captureEnabled else { return nil }
            let board = NSPasteboard.general
            let generation = board.changeCount
            alert.messageText = "允许此扩展读取剪贴板历史？"
            alert.informativeText = "\(title) 请求读取之前的第 \(offset) 条记录。授权仅用于本次请求。"
            alert.addButton(withTitle: "允许读取")
            alert.addButton(withTitle: "取消")
            guard await confirm(alert), current(), board.changeCount == generation else { return nil }
            let isPrivate = extensionClipboardIsPrivate(board)
            let currentText = isPrivate ? nil : board.string(forType: .string)
            let fileURLs = isPrivate ? [] : (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
            guard let item = await model.clipboard.extensionHistory(offset: offset, currentText: currentText,
                       currentFile: fileURLs.count == 1 ? fileURLs.first?.path : nil),
                  current(), board.changeCount == generation else { return nil }
            switch item {
            case .content(let fields): result = fields
            case .file(let path):
                let url = URL(fileURLWithPath: path)
                let fileAlert = NSAlert()
                fileAlert.messageText = "允许此扩展使用历史中的文件？"
                let display = path.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? "�" : String($0) }.joined()
                fileAlert.informativeText = String(display.suffix(512))
                fileAlert.addButton(withTitle: "允许使用")
                fileAlert.addButton(withTitle: "取消")
                // Pin the identity before the user sees the prompt; do not
                // accept a new file installed at the same path during consent.
                guard let token = issueHistoryFile(url), await confirm(fileAlert), current(),
                      board.changeCount == generation, resolveFile(token) == url else { return nil }
                result = ["file": token]
            }
        case .trash(let tokens):
            let urls = tokens.compactMap(resolveFile)
            guard urls.count == tokens.count, Set(urls).count == urls.count else { return nil }
            let paths = urls.map { $0.standardizedFileURL.pathComponents }
            guard !paths.enumerated().contains(where: { entry in
                paths.enumerated().contains { $0.offset != entry.offset && $0.element.starts(with: entry.element) }
            }) else { return nil }
            alert.messageText = "将 \(urls.count) 项移到废纸篓？"
            alert.informativeText = urls.map { url in
                let display = url.path.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? "�" : String($0) }.joined()
                return "• " + String(display.suffix(240))
            }.joined(separator: "\n")
            alert.addButton(withTitle: "移到废纸篓")
            alert.addButton(withTitle: "取消")
            guard await confirm(alert), current(),
                  tokens.compactMap(resolveFile) == urls else { return nil }
            let outcome: (moved: Int, success: Bool) = await withCheckedContinuation { continuation in
                NSWorkspace.shared.recycle(urls) { destinations, error in
                    continuation.resume(returning: (destinations.count, error == nil && destinations.count == urls.count))
                }
            }
            guard current() else { return nil }
            result = ["moved": String(outcome.moved), "status": outcome.success ? "success" : "incomplete"]
        default: return nil
        }
        return try? JSONEncoder().encode(result)
    }

    @MainActor func extensionDesktopBrowser(_ interaction: MacOSReviewedDesktopAction.Interaction,
        session: MacOSReviewedBrowserSession, lease: @escaping @Sendable () -> Bool, current: () -> Bool) async -> Data? {
        guard current(), lease(), !Task.isCancelled else { return nil }
        let result: Data?
        switch interaction {
        case .browserTabs: result = await session.tabs(authorized: lease)
        case .browserText(let options): result = await session.text(options, authorized: lease)
        default: return nil
        }
        return current() && lease() && !Task.isCancelled ? result : nil
    }

    @MainActor private func extensionWindowAccessAllowed(_ target: NSRunningApplication?) -> Bool {
        AXIsProcessTrusted() && UserDefaults.standard.bool(forKey: WindowManagementModule.permissionKey)
            && model.launcherModules?.isModuleEnabled(.init(rawValue: WindowManagementModule.id)) == true
            && target?.isTerminated != true && previousApplication?.processIdentifier == target?.processIdentifier
    }

    @MainActor func extensionDesktopWindowChange(_ change: MacOSReviewedWindowChange, target: NSRunningApplication?,
        scope: SystemNavigation.ReviewedWindowScope, lease: @escaping @Sendable () -> Bool, current: () -> Bool) async -> Data? {
        guard let target, target.activationPolicy == .regular,
              target.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let hostLease = WindowManagementModule.reviewedAuthorization.lease() else { return nil }
        let featureKey = WindowManagementModule.permissionKey
        let disabledKey = LauncherModuleRegistry.disabledModulesPreferenceKey
        let moduleID = WindowManagementModule.id
        let completeLease: @Sendable () -> Bool = {
            lease() && hostLease() && UserDefaults.standard.bool(forKey: featureKey)
                && UserDefaults.standard.stringArray(forKey: disabledKey)?.contains(moduleID) != true
        }
        guard await SystemNavigation.shared.changeReviewedWindow(change, in: target, scope: scope, current: {
            current() && completeLease() && self.extensionWindowAccessAllowed(target)
        }, lease: completeLease) else { return nil }
        return Data("{}".utf8)
    }

    @MainActor func extensionDesktopWindows(_ query: MacOSReviewedDesktopAction.Query, target: NSRunningApplication?,
        scope: SystemNavigation.ReviewedWindowScope, current: () -> Bool) async -> Data? {
        func allowed() -> Bool {
            current() && !Task.isCancelled && extensionWindowAccessAllowed(target)
        }
        guard query.readsWindows, allowed(),
              let result = await SystemNavigation.shared.reviewedWindows(visible: query == .visibleWindows, target: target, scope: scope),
              allowed() else { return nil }
        let encoder = JSONEncoder()
        if query == .visibleWindows {
            // The same reply also traverses the stricter no-view frame budget.
            for count in stride(from: result.count, through: 0, by: -1) {
                guard let encoded = try? encoder.encode(Array(result.prefix(count))) else { return nil }
                if encoded.count <= 8 * 1024 { return encoded }
            }
            return nil
        }
        return result.first.flatMap { try? encoder.encode($0) }
    }

    @MainActor func extensionDesktopQuery(_ query: MacOSReviewedDesktopAction.Query, url: URL?,
                                         target: NSRunningApplication?, selection: inout MacOSReviewedFileSelection) -> Data? {
        let workspace = NSWorkspace.shared
        func application(_ url: URL, name: String? = nil) -> [String: String]? {
            guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { return nil }
            let title = name ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? url.deletingPathExtension().lastPathComponent
            var result = ["name": String(title.prefix(128)), "bundleId": String(id.prefix(256))]
            #if KEYLANE_LOCAL_STORE_TEST
            if query == .applications { result["path"] = url.path }
            #endif
            return result
        }
        let value: Any
        switch query {
        case .clipboardText, .transformSelection, .readFile, .activeWindow, .visibleWindows: return nil
        case .clipboard:
            let board = NSPasteboard.general
            guard !extensionClipboardIsPrivate(board) else { return nil }
            var item: [String: String] = [:]
            if let text = board.string(forType: .string), text.utf8.count <= 4096 { item["text"] = text }
            if let html = board.string(forType: .html), html.utf8.count <= 4096 { item["html"] = html }
            let paths = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
            if let refs = selection.replace(field: "clipboard", picks: Array(paths.prefix(1))), let file = refs.first { item["file"] = file.token }
            value = item
        case .selectedFinderItems:
            guard target?.bundleIdentifier == "com.apple.finder", target?.isTerminated == false,
                  model.finderAutomation.available, let urls = FinderSelectionURLs.read(),
                  let refs = selection.replace(field: "finder", picks: urls) else { return nil }
            value = refs.map { ["path": $0.token] }
        case .selectedText:
            guard let target, let element = SnippetTextTarget.focused(in: target),
                  let text = SnippetTextTarget.attribute(kAXSelectedTextAttribute, of: element) as? String,
                  text.utf8.count <= 4096 else { return nil }
            value = text
        case .frontmostApplication:
            guard let target, !target.isTerminated, let url = target.bundleURL, let info = application(url, name: target.localizedName) else { return nil }
            value = info
        case .applications:
            let urls = url.map { workspace.urlsForApplications(toOpen: $0) }
                ?? (workspace.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.bundleURL) + model.apps)
            var seen = Set<String>()
            #if KEYLANE_LOCAL_STORE_TEST
            var apps: [[String: String]] = []
            var budget = 60 * 1024
            for url in urls.prefix(512) {
                guard let app = application(url), let id = app["bundleId"], seen.insert(id).inserted,
                      let data = try? JSONSerialization.data(withJSONObject: app), data.count + 1 <= budget else { continue }
                apps.append(app)
                budget -= data.count + 1
            }
            value = apps
            #else
            value = urls.prefix(256).lazy.compactMap { application($0) }.filter { seen.insert($0["bundleId"] ?? "").inserted }.prefix(32).map { $0 }
            #endif
        case .defaultApplication:
            guard let url, let app = workspace.urlForApplication(toOpen: url), let info = application(app) else { return nil }
            value = info
        }
        return try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
    }

    /// These panels only live while the selected-file lease is current. Quick
    /// Look completes when its visible preview closes, not when a window is queued.
    @MainActor func extensionSelectedFilePresentation(_ kind: MacOSReviewedDesktopAction.Kind, url: URL,
        owner: FilePresentationOwner, current: @escaping @MainActor () -> Bool) async -> Data? {
        guard current(), !Task.isCancelled else { return nil }
        let done = Data("{}".utf8)
        switch kind {
        case .preview:
            let preview = FilePreview.shared
            preview.show(url, owner: owner)
            guard preview.isVisible(owner: owner) else { return nil }
            defer { preview.dismiss(owner: owner) }
            while preview.isVisible(owner: owner) {
                guard current(), !Task.isCancelled else { return nil }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return nil }
            }
            return current() && !Task.isCancelled ? done : nil
        case .openWith:
            extensionDesktopFocusHolds += 1
            let expiry = Task { @MainActor in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                    if !current() {
                        FileActionsWindow.shared.dismiss(owner: owner)
                        return
                    }
                }
            }
            defer {
                expiry.cancel()
                extensionDesktopFocusHolds -= 1
            }
            let opened: Bool = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    guard current(), !Task.isCancelled else { continuation.resume(returning: false); return }
                    FileActionsWindow.shared.show([url], page: "open", owner: owner, authorization: current,
                                                  completion: { continuation.resume(returning: $0) })
                }
            } onCancel: {
                Task { @MainActor in FileActionsWindow.shared.dismiss(owner: owner) }
            }
            return opened && current() && !Task.isCancelled ? done : nil
        default: return nil
        }
    }

    @MainActor func extensionDesktopOperation(_ action: MacOSReviewedDesktopAction, url: URL?, target: NSRunningApplication?,
                                              expectedSelection: SnippetTextTarget.Position? = nil,
                                              expectedClipboardGeneration: Int? = nil,
                                              current: @escaping @MainActor () -> Bool) async -> Data? {
        guard current(), !Task.isCancelled else { return nil }
        let workspace = NSWorkspace.shared
        let done = Data("{}".utf8)
        switch action.kind {
        case .copy, .paste:
            let board = NSPasteboard.general
            let content = ExtensionClipboardContent(text: action.text, html: action.html, file: url?.path)
            func canWrite() -> Bool {
                current() && !Task.isCancelled && (expectedClipboardGeneration.map { board.changeCount == $0 } ?? true)
            }
            if action.kind == .copy {
                if let expectedSelection {
                    guard let target, let now = SnippetTextTarget.position(in: target),
                          CFEqual(now.element, expectedSelection.element),
                          now.range.location == expectedSelection.range.location, now.range.length == expectedSelection.range.length,
                          now.text.utf16.elementsEqual(expectedSelection.text.utf16) else { return nil }
                }
                return canWrite() && content.write(to: board, concealed: action.concealed == true) ? done : nil
            }
            guard model.crossAppPaste.available, let target, !target.isTerminated, !extensionPastePending else { return nil }
            if url != nil {
                // A file operation has a dispatch receipt, not an editable-text receipt.
                // Recheck the selection identity, lease, focus and board generation before dispatch.
                guard action.target != nil, expectedSelection == nil, expectedClipboardGeneration == nil,
                      canWrite(), content.write(to: board, concealed: action.concealed == true) else { return nil }
                let generation = board.changeCount
                let sent: Bool = await withCheckedContinuation { continuation in
                    var dispatched = false
                    pasteIntoPreviousApplication(keepOpen: true, isFile: true, clipboardGeneration: generation,
                        targetApplication: target, validation: { current() && !Task.isCancelled },
                        didFinish: { continuation.resume(returning: dispatched) },
                        didDispatch: { dispatched = true })
                }
                return sent && current() && !Task.isCancelled ? done : nil
            }
            guard let text = action.text, !text.isEmpty,
                  let original = SnippetTextTarget.position(in: target),
                  let receipt = MacOSVerifiedTextPaste(baseline: original.text, location: original.range.location,
                                                     length: original.range.length, replacement: text),
                  current(), !Task.isCancelled else { return nil }
            if let expectedSelection {
                guard CFEqual(expectedSelection.element, original.element),
                      receipt.matchesBefore(text: expectedSelection.text, location: expectedSelection.range.location,
                                            length: expectedSelection.range.length) else { return nil }
            }
            guard canWrite(), content.write(to: board, concealed: action.concealed == true) else { return nil }
            let generation = board.changeCount
            let verified: Bool = await withCheckedContinuation { continuation in
                var sent = false
                pasteIntoPreviousApplication(keepOpen: true, clipboardGeneration: generation, targetApplication: target,
                    validation: { current() && !Task.isCancelled },
                    willDispatch: {
                        guard current(), let now = SnippetTextTarget.position(in: target),
                              CFEqual(now.element, original.element) else { return false }
                        return receipt.matchesBefore(text: now.text, location: now.range.location, length: now.range.length)
                    }, didFinish: {
                        if !sent { continuation.resume(returning: false) }
                    }, didDispatch: {
                        sent = true
                        Task { @MainActor in
                            for _ in 0..<6 {
                                guard current(), !target.isTerminated else { break }
                                if let observed = SnippetTextTarget.position(in: target), CFEqual(observed.element, original.element),
                                   receipt.matchesAfter(text: observed.text, location: observed.range.location,
                                                        length: observed.range.length) {
                                    continuation.resume(returning: true)
                                    return
                                }
                                try? await Task.sleep(for: .milliseconds(35))
                            }
                            continuation.resume(returning: false)
                        }
                    })
            }
            return verified && current() && !Task.isCancelled ? done : nil
        case .clear:
            NSPasteboard.general.clearContents()
            return done
        case .browser, .open:
            guard let url else { return nil }
            extensionDesktopFocusHolds += 1
            defer { extensionDesktopFocusHolds -= 1 }
            let configuration = NSWorkspace.OpenConfiguration()
            let opened: Bool = await withCheckedContinuation { continuation in
                let completed = OSAllocatedUnfairLock(initialState: false)
                let settle: @Sendable (Bool) -> Void = { success in
                    // AppKit can deliver after a timeout; release the host exactly once.
                    let first = completed.withLock { finished in
                        guard !finished else { return false }
                        finished = true
                        return true
                    }
                    if first { continuation.resume(returning: success) }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) { settle(false) }
                let finish: @Sendable (NSRunningApplication?, (any Error)?) -> Void = { app, error in settle(app != nil && error == nil) }
                if let identifier = action.application {
                    guard let app = workspace.urlForApplication(withBundleIdentifier: identifier),
                          workspace.urlsForApplications(toOpen: url).contains(app) else {
                        settle(false)
                        return
                    }
                    workspace.open([url], withApplicationAt: app, configuration: configuration, completionHandler: finish)
                } else { workspace.open(url, configuration: configuration, completionHandler: finish) }
            }
            return opened && current() && !Task.isCancelled ? done : nil
        case .reveal:
            guard let url else { return nil }
            extensionDesktopFocusHolds += 1
            defer { extensionDesktopFocusHolds -= 1 }
            return workspace.selectFile(url.path, inFileViewerRootedAtPath: url.deletingLastPathComponent().path) ? done : nil
        case .openWith, .preview, .trash: return nil
        }
    }

    @MainActor func extensionClipboardIsPrivate(_ board: NSPasteboard) -> Bool {
        let types: Set<String> = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType"]
        return board.types?.contains { types.contains($0.rawValue) } == true
    }
}

let fixtureHome = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"]!, isDirectory: true)
precondition(URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath() == fixtureHome.resolvingSymlinksInPath())
precondition(Bundle.main.bundleIdentifier?.hasPrefix("org.keylane.test.command-actions.") == true)
precondition(application.delegate == nil, "No window presentation or hotkey registration in this fixture")
let fixtureModel = Model()
let id = CommandID(rawValue: "dictionary")
let entry = Entry(id: id.rawValue, commandID: id, name: "合成命令", detail: "", symbol: "book")
let registry = fixtureModel.launcherModules!
let destination = registry.commandSettingsDestination(for: entry)!
let items = fixtureModel.commandConfigurationActions(for: entry, destination: destination)
let command = items.first { $0.id == CommandActionEditor.configureActionID }!
let children = command.submenu!.items
let update = children.first { $0.id == "update-command-shortcut" }!
let editor = update.submenu!.commandEditor!
precondition(update.enabled && editor.entry.commandID == id && editor.kind == .shortcut)

var operations: [String] = []
let menu = editor.shortcutMenu(model: fixtureModel, back: { operations.append("back") })
menu.cancel { operations.append("cancel") }
precondition(operations == ["cancel", "back"] && fixtureModel.bindings[id.rawValue] == nil)
print("PASS Launcher edit route and cancel without saving")

operations = []
menu.close { operations.append("close") }
precondition(operations == ["close"] && fixtureModel.bindings[id.rawValue] == nil)
let syntheticKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .option],
    timestamp: 1, windowNumber: 0, context: nil, characters: ",", charactersIgnoringModifiers: ",",
    isARepeat: false, keyCode: 43)!
let forwarded = ShortcutRecorder.LauncherMenu.handleKeyDown(syntheticKey, hasModifiers: true,
    cancel: { fatalError("unexpected cancel") }, confirm: { fatalError("unexpected confirm") },
    clear: { fatalError("unexpected clear") }, record: { operations.append("record") })
precondition(forwarded == nil && operations == ["close", "record"] && fixtureModel.bindings[id.rawValue] == nil)
print("PASS close is not confirmation and a synthetic Launcher action chord is consumed while recording")

operations = []
let chord = Shortcut(key: 18, modifiers: ShortcutModifierFamily.command.rawValue | ShortcutModifierFamily.control.rawValue)
menu.submit(chord, prepare: { operations.append("prepare") }, finish: { operations.append("finish") },
            failed: { fatalError($0.localizedDescription) })
precondition(operations == ["prepare", "finish", "back"] && fixtureModel.bindings[id.rawValue] == chord)
let saved = try JSONDecoder().decode([String: Shortcut].self, from: UserDefaults.standard.data(forKey: "shortcuts")!)
precondition(saved[id.rawValue] == chord)
print("PASS Launcher saves via the actual model handler")

fixtureModel.disabledCommands.insert(id.rawValue)
operations = []
menu.submit(nil, prepare: { operations.append("prepare") }, finish: { fatalError("closed on failure") },
            failed: { operations.append($0.localizedDescription) })
precondition(operations.count == 2 && operations[0] == "prepare" && operations[1].contains("不可绑定"))
precondition(fixtureModel.bindings[id.rawValue] == chord)
print("PASS stale unavailable command rejects save and stays in the editor")

let fnSide = Shortcut(key: 0, modifiers: Shortcut.fnMask | ShortcutModifierFamily.option.rawValue)
    .cyclingSide(of: .option).cyclingSide(of: .option)
var capture = ShortcutRecordingInput(existing: chord)
capture.ordinaryKeyDown(fnSide)
capture.ordinaryKeyUp(0)
var delivered: Shortcut?
let sink = ShortcutRecorder.LauncherMenu(save: { delivered = $0 }, back: {})
sink.submit(capture.draft, prepare: {}, finish: {}, failed: { fatalError($0.localizedDescription) })
precondition(delivered == fnSide && delivered?.modifierSides?[.option] == .right && delivered?.usesFn == true)
var retries = 0
let rejected = ShortcutRecorder.LauncherMenu(save: { _ in throw ShortcutManager.Failure("fixture registration failed") },
                                             back: { fatalError("went back after failure") })
rejected.submit(capture.draft, prepare: {}, finish: { fatalError("finished on failure") }, failed: { error in
    precondition(error.localizedDescription == "fixture registration failed")
    retries += 1
})
precondition(retries == 1 && capture.draft == fnSide)
print("PASS Fn and right-side draft survives submission and registration failure")

precondition(children.first { $0.id == "open-command-settings" }!.invoke())
precondition(fixtureModel.settingsPage == destination.commandPage)
let reveal = fixtureModel.settingsCommandReveal!
precondition(reveal.command?.id == id && reveal.command?.aliasKey == destination.aliasKey)
precondition(reveal.itemID == "launcher-command:dictionary")
precondition(application.windows.isEmpty, "Fixture must not create or present a window")
print("PASS menu action routes to the exact Settings page and row without opening a window")

let wifiID = CommandID(rawValue: "system-setting:wifi")
let wifi = Entry(id: wifiID.rawValue, commandID: wifiID, name: "Wi-Fi", detail: "",
                 symbol: "wifi", rankingKind: .systemSetting)
let wifiDestination = registry.commandSettingsDestination(for: wifi)!
let settingsCatalog = registry.settingsCatalog
let systemSearch = settingsCatalog.page(wifiDestination.commandPage)!.commandRevealSearch!
let shortcutsSearch = settingsCatalog.page("shortcuts")!.commandRevealSearch!
func visibleSystemSettings() -> [String] {
    SystemCommandPreferences.visibleSettings(query: systemSearch.query, aliases: fixtureModel.aliases).map(\.id)
}
func applyBluetoothFilter() {
    systemSearch.query = "Bluetooth"
    systemSearch.searchPresented = true
    precondition(visibleSystemSettings().contains("system-setting:bluetooth") && !visibleSystemSettings().contains(wifiID.rawValue))
}
func openWiFiViaMenu() -> SettingsRevealRequest {
    let items = fixtureModel.commandConfigurationActions(for: wifi, destination: wifiDestination)
    let actions = items.first { $0.id == CommandActionEditor.configureActionID }!.submenu!.items
    precondition(actions.first { $0.id == "open-command-settings" }!.invoke())
    let target = fixtureModel.settingsCommandReveal!
    precondition(fixtureModel.settingsPage == wifiDestination.commandPage && target.command?.id == wifiID)
    precondition(systemSearch.query.isEmpty && !systemSearch.searchPresented && visibleSystemSettings().contains(wifiID.rawValue))
    return target
}

fixtureModel.openSettings(page: wifiDestination.commandPage)
applyBluetoothFilter()
shortcutsSearch.query = "unrelated shortcut filter"
shortcutsSearch.searchPresented = true
let samePageWiFi = openWiFiViaMenu()
precondition(shortcutsSearch.query == "unrelated shortcut filter" && shortcutsSearch.searchPresented)
print("PASS same-page Wi-Fi reveal resets System toolbar search and preserves a different page's filter")

applyBluetoothFilter()
fixtureModel.openSettings(page: "shortcuts")
fixtureModel.openSettings(page: wifiDestination.commandPage)
precondition(fixtureModel.settingsCommandReveal == nil && systemSearch.query == "Bluetooth")
fixtureModel.openSettings(page: "shortcuts")
let crossPageWiFi = openWiFiViaMenu()
precondition(crossPageWiFi.occurrence != samePageWiFi.occurrence)
applyBluetoothFilter()
let repeatedWiFi = openWiFiViaMenu()
precondition(repeatedWiFi.occurrence != crossPageWiFi.occurrence)
print("PASS cross-page and repeated Wi-Fi reveals clear filters; ordinary navigation retains them")

precondition(!repeatedWiFi.needsContextualFallback(knownRows: [repeatedWiFi.occurrence]))
precondition(reveal.needsContextualFallback(knownRows: [repeatedWiFi.occurrence]))
precondition(!SettingsRevealRequest(itemID: "ordinary-settings").needsContextualFallback(knownRows: []))
print("PASS real-row presence suppresses the fallback and only a missing command row requests it")

// Native layout only. Never order the window onto a display, make it key,
// activate the app or inject mouse/keyboard events. The rows are synthetic.
private final class RevealFixtureState: ObservableObject {
    @Published var target: SettingsRevealRequest?
    var acknowledged = Set<UUID>()
    var mountedRows = Set<String>()
}
private struct RevealRowProbe: View {
    let id: String
    let state: RevealFixtureState
    @Environment(\.highlightedSettingsCommand) private var highlight

    var body: some View {
        Color.clear
            .onAppear { state.mountedRows.insert(id) }
            .onDisappear { state.mountedRows.remove(id) }
            .onChange(of: highlight, initial: true) { _, occurrence in
                if let occurrence, state.target?.command?.id.rawValue == id {
                    state.acknowledged.insert(occurrence)
                }
            }
    }
}
private struct HiddenRevealFixture: View {
    struct Row: Identifiable {
        let id = UUID()
        let commandID: String
    }
    @ObservedObject var state: RevealFixtureState
    let rows = (0..<180).map { Row(commandID: "synthetic.row.\($0)") }

    var body: some View {
        SettingsPageContainer(pageID: "synthetic", title: "", symbol: "gearshape", subtitle: "",
                              target: state.target, showsHeader: false, headerScrolledAway: .constant(false)) {
            CommandSettingsList(items: rows, id: \.id, showsColumns: true, revealCommandID: \.commandID) { row in
                CommandSettingsEntry(title: row.commandID, alias: .constant(""), shortcut: nil,
                                     isEnabled: .constant(true), setShortcut: { _ in }) {
                    RevealRowProbe(id: row.commandID, state: state).id(row.commandID)
                }
            }
        }
        .frame(width: 680, height: 270)
    }
}
private let hiddenRevealState = RevealFixtureState()
private let hiddenRevealHost = NSHostingView(rootView: HiddenRevealFixture(state: hiddenRevealState))
let hiddenRevealWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 270),
                                  styleMask: [.borderless], backing: .buffered, defer: true)
hiddenRevealWindow.contentView = hiddenRevealHost
private func pulseHiddenReveal(seconds: TimeInterval = 0.04) {
    precondition(!hiddenRevealWindow.isVisible && !hiddenRevealWindow.isKeyWindow)
    hiddenRevealHost.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date.now.addingTimeInterval(seconds))
}
private func awaitHiddenReveal(_ description: String, until ready: () -> Bool) {
    let deadline = Date.now.addingTimeInterval(2)
    while Date.now < deadline && !ready() { pulseHiddenReveal() }
    precondition(ready(), description)
}
private func nativeScrollView(in view: NSView) -> NSScrollView? {
    if let view = view as? NSScrollView { return view }
    for child in view.subviews {
        if let scroll = nativeScrollView(in: child) { return scroll }
    }
    return nil
}
private func scrollHiddenList(_ scroll: NSScrollView, to y: CGFloat) -> CGFloat {
    let clip = scroll.contentView
    var proposed = clip.bounds
    proposed.origin.y = y
    let origin = clip.constrainBoundsRect(proposed).origin
    clip.scroll(to: origin)
    scroll.reflectScrolledClipView(clip)
    return origin.y
}
private func driveHiddenReveal(_ request: SettingsRevealRequest) {
    hiddenRevealState.target = request
    awaitHiddenReveal("The real virtualized row must become visible before highlighting") {
        hiddenRevealState.acknowledged.contains(request.occurrence)
    }
}
let farRow = SettingsRevealRequest.Command(page: "synthetic", id: .init(rawValue: "synthetic.row.158"),
                                           title: "far row", symbol: "gearshape", aliasKey: "synthetic")
let firstFarReveal = SettingsRevealRequest(command: farRow)
driveHiddenReveal(firstFarReveal)
precondition(hiddenRevealState.mountedRows.contains(farRow.id.rawValue))
let hiddenScroll = nativeScrollView(in: hiddenRevealHost)!
let centeredOrigin = hiddenScroll.contentView.bounds.origin.y
precondition(centeredOrigin > 1_000)
print("PASS container highlights the actual distant UUID row after its initial scroll")

_ = scrollHiddenList(hiddenScroll, to: 0)
awaitHiddenReveal("Target must recycle outside overscan") { !hiddenRevealState.mountedRows.contains(farRow.id.rawValue) }
pulseHiddenReveal(seconds: 3.15) // The highlight timer has expired before the row returns.
let edgeOrigin = scrollHiddenList(hiddenScroll, to: centeredOrigin + hiddenScroll.contentView.bounds.height * 0.35)
awaitHiddenReveal("Recycled target must mount near the edge") { hiddenRevealState.mountedRows.contains(farRow.id.rawValue) }
pulseHiddenReveal(seconds: 0.2)
precondition(abs(hiddenScroll.contentView.bounds.origin.y - edgeOrigin) < 1.5,
             "Recycled row recentered the already completed occurrence")
print("PASS scrolling back to the edge after recycling does not jump")

let secondFarReveal = SettingsRevealRequest(command: farRow)
driveHiddenReveal(secondFarReveal)
precondition(abs(hiddenScroll.contentView.bounds.origin.y - centeredOrigin) < 1.5)
print("PASS a new occurrence for the same command centers and highlights again")

let superseded = SettingsRevealRequest(command: farRow)
let latestRow = SettingsRevealRequest.Command(page: "synthetic", id: .init(rawValue: "synthetic.row.42"),
                                              title: "latest row", symbol: "gearshape", aliasKey: "latest")
let latest = SettingsRevealRequest(command: latestRow)
hiddenRevealState.target = superseded
driveHiddenReveal(latest)
pulseHiddenReveal(seconds: 0.2)
precondition(!hiddenRevealState.acknowledged.contains(superseded.occurrence))
precondition(hiddenScroll.contentView.bounds.origin.y < centeredOrigin - 1_000)
let session = SettingsCommandScrollSession()
session.begin(superseded.occurrence)
precondition(session.accept(superseded.occurrence, kind: .estimate))
session.begin(latest.occurrence)
precondition(!session.allows(superseded.occurrence, kind: .row) && !session.accept(superseded.occurrence, kind: .row))
precondition(session.accept(latest.occurrence, kind: .row))
precondition(!session.allows(latest.occurrence, kind: .estimate) && !session.allows(latest.occurrence, kind: .row))
print("PASS stale anchors cannot preempt the current request and neither anchor can scroll after its row completes")

private struct HiddenPageRevealFixture: View {
    @ObservedObject var state: RevealFixtureState
    let rows = (0..<140).map { "synthetic.row.\($0)" }
    let onFallback: (UUID) -> Void

    var body: some View {
        SettingsPageContainer(pageID: "synthetic", title: "", symbol: "gearshape", subtitle: "",
                              target: state.target, showsHeader: false, headerScrolledAway: .constant(false),
                              commandFallback: { request in
            AnyView(Text("fallback").onAppear { onFallback(request.occurrence) })
        }) {
            CommandSettingsList(items: rows, id: \.self, usesFixedRowHeights: false) { id in
                CommandSettingsEntry(title: id, alias: .constant(""), shortcut: nil,
                                     isEnabled: .constant(true), setShortcut: { _ in }) {
                    Color.clear.onAppear { state.mountedRows.insert(id) }
                }
            }
        }
        .frame(width: 680, height: 270)
    }
}
private let hiddenPageState = RevealFixtureState()
private var pageFallbacks = Set<UUID>()
private let hiddenPageHost = NSHostingView(rootView: HiddenPageRevealFixture(state: hiddenPageState) { pageFallbacks.insert($0) })
hiddenRevealWindow.contentView = hiddenPageHost
private func driveHiddenPage(until completed: () -> Bool) {
    let deadline = Date.now.addingTimeInterval(2)
    while Date.now < deadline && !completed() {
        hiddenPageHost.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date.now.addingTimeInterval(0.03))
    }
    precondition(!hiddenRevealWindow.isVisible && !hiddenRevealWindow.isKeyWindow)
}
let lazyRow = SettingsRevealRequest.Command(page: "synthetic", id: .init(rawValue: "synthetic.row.128"),
                                            title: "lazy row", symbol: "gearshape", aliasKey: "synthetic")
let lazyRequest = SettingsRevealRequest(command: lazyRow)
hiddenPageState.target = lazyRequest
driveHiddenPage { hiddenPageState.mountedRows.contains(lazyRow.id.rawValue) }
precondition(hiddenPageState.mountedRows.contains(lazyRow.id.rawValue) && !pageFallbacks.contains(lazyRequest.occurrence))
let absent = SettingsRevealRequest(command: .init(page: "synthetic", id: .init(rawValue: "absent"),
                                                  title: "absent", symbol: "gearshape", aliasKey: "absent"))
hiddenPageState.target = absent
driveHiddenPage { pageFallbacks.contains(absent.occurrence) }
precondition(pageFallbacks == [absent.occurrence])
print("PASS original lazy list mounts a distant row and actual settings container only shows fallback for an absent row")

private final class QuicklinkRevealEvidence {
    var rows = Set<UUID>()
    var fallbacks = Set<UUID>()
}
private struct HiddenQuicklinkRevealFixture: View {
    @ObservedObject var state: SettingsWindowState
    let page: LauncherSettingsPage
    let evidence: QuicklinkRevealEvidence

    var body: some View {
        SettingsPageContainer(pageID: page.id, title: "", symbol: "link", subtitle: "",
                              target: state.commandReveal?.command?.page == page.id ? state.commandReveal : nil,
                              showsHeader: false, headerScrolledAway: .constant(false),
                              commandFallback: { request in
            AnyView(Text("unexpected fallback").onAppear { evidence.fallbacks.insert(request.occurrence) })
        }, content: page.content)
        .onPreferenceChange(SettingsCommandRowPresence.self) { evidence.rows = $0 }
        .frame(width: 680, height: 270)
    }
}

try fixtureModel.quicklinks.save(.init(id: "quicklink:review-target", title: "Target Link", template: "https://example.invalid/target"))
try fixtureModel.quicklinks.save(.init(id: "quicklink:review-unrelated", title: "Unrelated Link", template: "https://example.invalid/unrelated"))
let linkID = CommandID(rawValue: "quicklink:review-target")
let linkEntry = Entry(id: linkID.rawValue, commandID: linkID, name: "Target Link", detail: "", symbol: "link")
let linkDestination = registry.commandSettingsDestination(for: linkEntry)!
precondition(linkDestination.commandPage == "links")
let linksPage = registry.settingsCatalog.page(linkDestination.commandPage)!
let linksSearch = linksPage.commandRevealSearch!
private let linkWindowState = SettingsWindowState(model: fixtureModel)
private let linkEvidence = QuicklinkRevealEvidence()
private let linkHost = NSHostingView(rootView: HiddenQuicklinkRevealFixture(state: linkWindowState,
                                                                          page: linksPage, evidence: linkEvidence))
hiddenRevealWindow.contentView = linkHost
func driveLinkUI(_ predicate: () -> Bool) {
    let deadline = Date.now.addingTimeInterval(2)
    while Date.now < deadline && !predicate() {
        linkHost.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date.now.addingTimeInterval(0.03))
    }
    precondition(!hiddenRevealWindow.isVisible && !hiddenRevealWindow.isKeyWindow && predicate())
}
func excludeTargetLink() {
    linksSearch.query = "Unrelated"
    precondition(fixtureModel.quicklinks.library.search(linksSearch.query).map(\.id) == ["quicklink:review-unrelated"])
}
func revealTargetLink() -> SettingsRevealRequest {
    let items = fixtureModel.commandConfigurationActions(for: linkEntry, destination: linkDestination)
    precondition(items.first { $0.id == CommandActionEditor.configureActionID }!.submenu!.items
        .first { $0.id == "open-command-settings" }!.invoke())
    let request = fixtureModel.settingsCommandReveal!
    precondition(linksSearch.query.isEmpty && request.command?.id == linkID)
    driveLinkUI { linkEvidence.rows.contains(request.occurrence) }
    precondition(!linkEvidence.fallbacks.contains(request.occurrence))
    return request
}

fixtureModel.openSettings(page: "links")
excludeTargetLink()
let sameLink = revealTargetLink()
excludeTargetLink()
precondition(fixtureModel.settingsCommandReveal == nil)
driveLinkUI { !linkEvidence.rows.contains(sameLink.occurrence) }
let repeatedLink = revealTargetLink()
precondition(sameLink.occurrence != repeatedLink.occurrence)
excludeTargetLink()
fixtureModel.openSettings(page: "keylane.system")
systemSearch.query = "Bluetooth"
let crossPageLink = revealTargetLink()
precondition(crossPageLink.occurrence != repeatedLink.occurrence && systemSearch.query == "Bluetooth")
precondition(linkEvidence.fallbacks.isEmpty)
print("PASS actual Quicklinks rows survive excluded-filter same-page, repeated and cross-page reveals; new user search resumes without fallback")


let manageLinksID = CommandID(rawValue: "manage-quicklinks")
let manageLinks = Entry(id: manageLinksID.rawValue, commandID: manageLinksID, name: "Manage Quicklinks", detail: "", symbol: "link")
let manageLinksDestination = registry.commandSettingsDestination(for: manageLinks)!
let manageLinksAction = fixtureModel.commandConfigurationActions(for: manageLinks, destination: manageLinksDestination)
    .first { $0.id == CommandActionEditor.configureActionID }!.submenu!.items
    .first { $0.id == "open-command-settings" }!
precondition(manageLinksAction.invoke())
let manageReveal = fixtureModel.settingsCommandReveal!
driveLinkUI { linkEvidence.fallbacks.contains(manageReveal.occurrence) }
precondition(!linkEvidence.rows.contains(manageReveal.occurrence))
print("PASS Quicklinks management command with no native list row still receives the contextual fallback")

private struct HiddenHotkeyRevealFixture: View {
    @ObservedObject var state: SettingsWindowState
    let content: () -> AnyView
    let evidence: QuicklinkRevealEvidence

    var body: some View {
        SettingsPageContainer(pageID: "hotkeys", title: "", symbol: "command", subtitle: "",
                              target: state.commandReveal?.command?.page == "hotkeys" ? state.commandReveal : nil,
                              showsHeader: false, headerScrolledAway: .constant(false), commandFallback: { request in
            AnyView(Text("hotkey fallback").onAppear { evidence.fallbacks.insert(request.occurrence) })
        }, content: content)
        .onPreferenceChange(SettingsCommandRowPresence.self) { evidence.rows = $0 }
        .frame(width: 680, height: 270)
    }
}

let keyboardCommandID = CommandID(rawValue: "show-shortcut-keyboard")
let keyboardEntry = Entry(id: keyboardCommandID.rawValue, commandID: keyboardCommandID,
                          name: "显示键盘快捷键", detail: "", symbol: "keyboard")
let keyboardDestination = registry.commandSettingsDestination(for: keyboardEntry)!
precondition(keyboardDestination.commandPage == "hotkeys")
let hotkeysPage = registry.settingsCatalog.page("hotkeys")!
let hotkeysSearch = hotkeysPage.commandRevealSearch as! ShortcutSettingsControls
let hostGroupID = "keylane.host"
let systemGroupID = SystemActionsModule.id.rawValue
let hiddenGroupsKey = "hiddenShortcutSettingsGroups"
fixtureModel.openSettings(page: "hotkeys")
private let hotkeyWindowState = SettingsWindowState(model: fixtureModel)
private let hotkeyEvidence = QuicklinkRevealEvidence()
private func hotkeyHosting(_ content: @escaping () -> AnyView) -> NSHostingView<HiddenHotkeyRevealFixture> {
    let host = NSHostingView(rootView: HiddenHotkeyRevealFixture(state: hotkeyWindowState, content: content, evidence: hotkeyEvidence))
    hiddenRevealWindow.contentView = host
    return host
}
private func driveHotkeys(_ host: NSHostingView<HiddenHotkeyRevealFixture>, _ scenario: String,
                          until predicate: () -> Bool) {
    let deadline = Date.now.addingTimeInterval(2)
    while Date.now < deadline && !predicate() {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date.now.addingTimeInterval(0.03))
    }
    precondition(!hiddenRevealWindow.isVisible && !hiddenRevealWindow.isKeyWindow && predicate(), "Hotkey reveal did not resolve: \(scenario); rows \(hotkeyEvidence.rows); fallbacks \(hotkeyEvidence.fallbacks); target \(String(describing: fixtureModel.settingsCommandReveal))")
}
private func openKeyboardSettings(_ host: NSHostingView<HiddenHotkeyRevealFixture>, _ scenario: String) -> SettingsRevealRequest {
    let items = fixtureModel.commandConfigurationActions(for: keyboardEntry, destination: keyboardDestination)
    precondition(items.first { $0.id == CommandActionEditor.configureActionID }!.submenu!.items
        .first { $0.id == "open-command-settings" }!.invoke())
    let request = fixtureModel.settingsCommandReveal!
    precondition(request.command?.id == keyboardCommandID && hotkeysSearch.query.isEmpty)
    driveHotkeys(host, scenario) { hotkeyEvidence.rows.contains(request.occurrence) }
    precondition(!hotkeyEvidence.fallbacks.contains(request.occurrence))
    return request
}

private let initialHotkeyHost = hotkeyHosting(hotkeysPage.content)
let initiallyFolded = ShortcutSettingsGroupDisclosure()
precondition(!initiallyFolded.isExpanded(hostGroupID, searching: false) && initiallyFolded.isExpanded(systemGroupID, searching: false))
let firstKeyboardReveal = openKeyboardSettings(initialHotkeyHost, "initial or repeat")
let repeatedKeyboardReveal = openKeyboardSettings(initialHotkeyHost, "initial or repeat")
precondition(firstKeyboardReveal.occurrence != repeatedKeyboardReveal.occurrence)
fixtureModel.dismissCommandSettingsReveal(firstKeyboardReveal.occurrence)
precondition(fixtureModel.settingsCommandReveal == repeatedKeyboardReveal)
print("PASS actual hotkeys page exposes the initially folded Keylane group on each reveal")

fixtureModel.openSettings(page: "hotkeys")
var foldedByUser = ShortcutSettingsGroupDisclosure()
foldedByUser.setExpanded(true, for: hostGroupID, searching: false)
foldedByUser.setExpanded(false, for: hostGroupID, searching: false)
foldedByUser.setExpanded(false, for: systemGroupID, searching: false)
precondition(!foldedByUser.isExpanded(hostGroupID, searching: false) && !foldedByUser.isExpanded(systemGroupID, searching: false))
private let manualHotkeyHost = hotkeyHosting {
    AnyView(ShortcutSettingsPreferences(model: fixtureModel, selection: hotkeysSearch, disclosure: foldedByUser))
}
let manualFoldReveal = openKeyboardSettings(manualHotkeyHost, "manually folded or hidden")
fixtureModel.dismissCommandSettingsReveal(manualFoldReveal.occurrence)
driveHotkeys(manualHotkeyHost, "ordinary dismissal or missing row") { !hotkeyEvidence.rows.contains(manualFoldReveal.occurrence) }
precondition(hotkeyEvidence.fallbacks.isEmpty)
print("PASS manually collapsed group can reveal its native row and dismissal does not generate fallback")

UserDefaults.standard.set(hostGroupID, forKey: hiddenGroupsKey)
hotkeysSearch.category = systemGroupID
hotkeysSearch.query = "a-filter-that-excludes-keyboard"
hotkeysSearch.searchPresented = true
let hiddenKeyboardReveal = openKeyboardSettings(manualHotkeyHost, "manually folded or hidden")
precondition(hotkeysSearch.category == systemGroupID && !hotkeysSearch.searchPresented)
precondition(UserDefaults.standard.string(forKey: hiddenGroupsKey) == hostGroupID)
hotkeysSearch.query = "ordinary new search"
precondition(fixtureModel.settingsCommandReveal == nil)
driveHotkeys(manualHotkeyHost, "ordinary dismissal or missing row") { !hotkeyEvidence.rows.contains(hiddenKeyboardReveal.occurrence) }
let whileHiddenAgain = openKeyboardSettings(manualHotkeyHost, "manually folded or hidden")
precondition(whileHiddenAgain.occurrence != hiddenKeyboardReveal.occurrence && hotkeyEvidence.fallbacks.isEmpty)
fixtureModel.openSettings(page: "hotkeys")
precondition(UserDefaults.standard.string(forKey: hiddenGroupsKey) == hostGroupID)
print("PASS hidden group and category are bypassed only during reveal; toolbar text clears and ordinary search resumes")

let missingHotkeyID = CommandID(rawValue: "fixture.no-hotkey-row")
let missingHotkey = Entry(id: missingHotkeyID.rawValue, commandID: missingHotkeyID, name: "Missing", detail: "", symbol: "command")
fixtureModel.openCommandSettings(missingHotkey, destination: .init(extensionPage: "general", commandPage: "hotkeys",
                                                                    aliasKey: missingHotkeyID.rawValue))
let missingHotkeyReveal = fixtureModel.settingsCommandReveal!
driveHotkeys(manualHotkeyHost, "ordinary dismissal or missing row") { hotkeyEvidence.fallbacks.contains(missingHotkeyReveal.occurrence) }
precondition(!hotkeyEvidence.rows.contains(missingHotkeyReveal.occurrence))
print("PASS only genuinely missing hotkey command takes the contextual fallback")

private final class FolderFixtureState: ObservableObject {
    @Published var target: SettingsRevealRequest?
    @Published var showsPage = true
    var rows = Set<UUID>()
    var pending = Set<UUID>()
    var fallbacks = Set<UUID>()
}
private struct FolderRevealFixture: View {
    @ObservedObject var state: FolderFixtureState
    let controller: SystemShortcutsController
    let search = SettingsSearchControls()
    var body: some View {
        if state.showsPage { settingsPage }
    }
    private var settingsPage: some View {
        SettingsPageContainer(pageID: "shortcuts", title: "", symbol: "bolt", subtitle: "",
                              target: state.target, showsHeader: false, headerScrolledAway: .constant(false),
                              commandFallback: { request in
            AnyView(Text("folder fallback").onAppear { state.fallbacks.insert(request.occurrence) })
        }, content: { AnyView(SystemShortcutsPreferences(model: fixtureModel, controller: controller, search: search)) })
        .onPreferenceChange(SettingsCommandRowPresence.self) { state.rows = $0 }
        .onPreferenceChange(SettingsCommandRowPending.self) { state.pending = $0 }
        .frame(width: 680, height: 270)
    }
}
private func runFolderScenario(_ mode: String) throws {
    let root = fixtureHome.appendingPathComponent(mode)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let executable = root.appendingPathComponent("shortcuts")
    let script = """
        #!/bin/sh
        cd "$(dirname "$0")" || exit 2
        case "$2" in
        --folders)
          touch started
          while [ ! -f ready ]; do sleep .03; done
          [ ! -f failed ] || exit 1
          cat folders
          ;;
        --folder-name) cat "$3" ;;
        *) cat entries ;;
        esac
        """
    try script.write(to: executable, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    func write(_ name: String, _ value: String = "") throws {
        try value.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    let ids = (0..<180).map { String(format: "00000000-0000-4000-8000-%012d", $0) }
    let lines = ids.enumerated().map { String(format: "Command %03d", $0.offset) + " (\($0.element))\n" }
    let row = 158
    try write("entries", lines.joined())
    let firstFolder = "00000000-0000-4000-8000-000000001001"
    let otherFolder = "00000000-0000-4000-8000-000000001002"
    try write("folders", mode == "empty" ? "" : "First (\(firstFolder))\nOther (\(otherFolder))\n")
    let firstGroup = (row - 36)...row
    try write(firstFolder, lines[firstGroup].joined())
    try write(otherFolder, lines.enumerated().filter { !firstGroup.contains($0.offset) }.map(\.element).joined())
    if mode == "failure" { try write("failed") }

    let controller = SystemShortcutsController(loadsIcons: false, executable: executable,
                                               folderRefreshTimeout: mode == "timeout" ? 1.5 : 8)
    let state = FolderFixtureState()
    func request() -> SettingsRevealRequest {
        SettingsRevealRequest(command: .init(page: "shortcuts", id: .init(rawValue: "shortcut:\(ids[row])"),
                                             title: "Command 158", symbol: "bolt", aliasKey: "fixture"))
    }
    var current = request()
    state.target = current
    func attach() -> NSHostingView<FolderRevealFixture> {
        let host = NSHostingView(rootView: FolderRevealFixture(state: state, controller: controller))
        hiddenRevealWindow.contentView = host
        return host
    }
    let host = attach()
    func wait(_ label: String, seconds: Double = 5, for predicate: () -> Bool) {
        let deadline = Date.now.addingTimeInterval(seconds)
        while !predicate(), Date.now < deadline {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date.now.addingTimeInterval(0.03))
        }
        precondition(predicate(), "\(mode): \(label); y \(scrollY()), target \(current.occurrence), rows \(state.rows), pending \(state.pending), fallbacks \(state.fallbacks)")
        precondition(!hiddenRevealWindow.isVisible && !hiddenRevealWindow.isKeyWindow)
    }
    func findScrollView(_ view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        return view.subviews.lazy.compactMap { findScrollView($0) }.first
    }
    func scrollY() -> CGFloat { findScrollView(host)?.contentView.bounds.minY ?? 0 }
    wait("provisional list loads") {
        FileManager.default.fileExists(atPath: root.appendingPathComponent("started").path)
            && controller.entries.count == lines.count
    }
    RunLoop.main.run(until: Date.now.addingTimeInterval(0.25))
    precondition(controller.folderLayout == .awaitingFirstResult && scrollY() < 300
                 && state.pending.contains(current.occurrence) && state.fallbacks.isEmpty, "\(mode) consumed provisional flat layout")
    if mode == "cancel" {
        state.target = nil
        state.showsPage = false
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date.now.addingTimeInterval(0.15))
        try write("ready")
        RunLoop.main.run(until: Date.now.addingTimeInterval(0.15))
        precondition(controller.folderLayout == .awaitingFirstResult && state.fallbacks.isEmpty)
        current = request()
        state.target = current
        state.showsPage = true
    } else if mode != "timeout" {
        try write("ready")
    }
    let staysFlat = ["timeout", "failure", "empty"].contains(mode)
    wait("real row is located after settling") {
        !state.pending.contains(current.occurrence) && state.rows.contains(current.occurrence)
            && (staysFlat ? scrollY() > 3000 : (700..<2000).contains(scrollY()))
    }
    if mode == "timeout" || mode == "failure" {
        precondition(controller.folderLayout == .settled(nil) && scrollY() > 3000)
        try write("ready")
        RunLoop.main.run(until: Date.now.addingTimeInterval(0.2))
        precondition(controller.folderLayout == .settled(nil))
    } else if mode == "empty" {
        precondition(controller.folderLayout == .settled([]) && scrollY() > 3000)
    }
    if mode == "grouped" {
        let scroll = findScrollView(host)!
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 2200))
        scroll.reflectScrolledClipView(scroll.contentView)
        RunLoop.main.run(until: Date.now.addingTimeInterval(0.2))
        precondition(abs(scrollY() - 2200) < 120, "ordinary user scroll did not remain in place: \(scrollY())")
        let lastFolder = "00000000-0000-4000-8000-000000001003"
        try write("folders", "Other (\(otherFolder))\nZlast (\(lastFolder))\n")
        try write(otherFolder, lines.enumerated().filter { $0.offset != row }.map(\.element).joined())
        try write(lastFolder, lines[row])
        controller.refreshFolders()
        wait("periodic regroup") {
            guard case .settled(let folders?) = controller.folderLayout else { return false }
            return folders.last?.name == "Zlast"
        }
        RunLoop.main.run(until: Date.now.addingTimeInterval(0.2))
        precondition(scrollY() < 3500, "regrouping stole scroll: \(scrollY())")
        current = request()
        state.target = current
        wait("new request recenters the regrouped target") { state.rows.contains(current.occurrence) && scrollY() > 3500 }
    }
    precondition(state.fallbacks.isEmpty, "\(mode) showed fallback despite native row")
    hiddenRevealWindow.contentView = NSView()
    print("PASS 180 native shortcuts, initial folder layout: \(mode)")
}

for mode in ["grouped", "empty", "failure", "timeout", "cancel"] {
    try runFolderScenario(mode)
}

// Deliver events directly to the router, without posting them or installing a tap.
do {
    let binding = Shortcut(key: 9, modifiers: 768)
    precondition(binding.usesPhysicalKeyDown(for: "clipboard", trusted: true, start: { true }))
    precondition(!binding.usesPhysicalKeyDown(for: "dictionary", trusted: true, start: { true }))
    precondition(!Shortcut(gesture: .doubleLeftShift).usesPhysicalKeyDown(for: "clipboard", trusted: true, start: { true }))
    precondition(!binding.usesPhysicalKeyDown(for: "clipboard", trusted: false, start: { fatalError("AX unavailable") }))
    precondition(!binding.usesPhysicalKeyDown(for: "clipboard", trusted: true, start: { false }))
    print("PASS ordinary clipboard registration retains Carbon without AX or when tap creation fails")
    let tap = PhysicalShortcutEventTap()
    var secure = false
    var fired = [Bool]()
    tap.match = { shortcut, held in binding.matchesPhysicalChord(shortcut, held: held) ? 1 : nil }
    tap.dispatch = { _, released in fired.append(released) }
    func send(_ type: CGEventType, _ code: CGKeyCode, _ flags: CGEventFlags, repeated: Bool = false) {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: type != .keyUp)!
        event.type = type
        event.flags = flags
        event.setIntegerValueField(.keyboardEventAutorepeat, value: repeated ? 1 : 0)
        let forwarded = tap.routeKeyboardEvent(type, event, secureInput: secure)
        if secure { precondition(forwarded != nil) }
    }
    let both: CGEventFlags = [.maskCommand, .maskShift]
    send(.flagsChanged, 55, .maskCommand)
    send(.flagsChanged, 56, both)
    send(.flagsChanged, 55, .maskShift)
    send(.flagsChanged, 56, [])
    send(.keyDown, 9, [])
    send(.flagsChanged, 56, .maskShift)
    send(.flagsChanged, 55, both)
    send(.keyDown, 9, both, repeated: true)
    send(.keyUp, 9, both)
    send(.keyDown, 8, both)
    send(.keyUp, 8, both)
    precondition(fired.isEmpty)
    send(.keyDown, 9, both)
    send(.keyDown, 9, both, repeated: true)
    send(.flagsChanged, 55, .maskShift)
    send(.keyUp, 9, .maskShift)
    precondition(fired == [false, true])
    print("PASS clipboard chord requires a fresh V press and fires once")

    fired.removeAll()
    var pending = [UInt64]()
    tap.dispatch = { _, released in
        if !released { pending.append(tap.inputGeneration) }
        fired.append(released)
    }
    send(.keyDown, 9, both)
    secure = true
    send(.flagsChanged, 55, .maskShift)
    send(.keyUp, 9, [])
    send(.keyDown, 9, both)
    secure = false
    send(.flagsChanged, 55, .maskCommand)
    send(.flagsChanged, 56, both)
    send(.keyDown, 9, both, repeated: true)
    send(.keyUp, 9, both)
    precondition(fired == [false, true] && pending.count == 1 && pending[0] != tap.inputGeneration)
    send(.keyDown, 9, both)
    send(.keyDown, 9, both, repeated: true)
    send(.keyUp, 9, both)
    precondition(fired == [false, true, false, true] && pending.filter { $0 == tap.inputGeneration }.count == 1)
    tap.dispatch = nil
    print("PASS simulated Secure Input invalidates pending presses and requires one fresh clipboard chord")
}

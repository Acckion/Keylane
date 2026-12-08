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

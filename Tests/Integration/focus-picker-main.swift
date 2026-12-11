// Actual production form, host and panel with isolated data. No Model/Delegate,
// services, real browser, system Focus, application blocking or permission request.
setbuf(stdout, nil)
let backgroundOnly = ProcessInfo.processInfo.environment["KEYLANE_FOCUS_UI_BACKGROUND"] == "1"
let app = NSApplication.shared
app.setActivationPolicy(backgroundOnly ? .prohibited : .accessory); app.finishLaunching()
let directory = FileManager.default.temporaryDirectory.appendingPathComponent("FocusPicker-" + UUID().uuidString)
let suite = "org.keylane.focus.picker." + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
let registry = MenuBarRegistry(preferences: defaults)
let controller = FocusController(registry: registry, defaults: defaults, directory: directory,
    authorization: .init(check: { false }, request: { _ in preconditionFailure("No permission requests") }, guidance: "Fixture"),
    observeSystemFocus: false)
let theme = ThemeStore(defaults: defaults)
let fixtures = directory.appendingPathComponent("SyntheticApps")
try FileManager.default.createDirectory(at: fixtures, withIntermediateDirectories: true)
let appItems: [ApplicationPreferenceItem] = try (["Alpha", "Beta"] + (2..<12).map { "Synthetic-\($0)" }).map { name in
    let url = fixtures.appendingPathComponent(name + ".app")
    try FileManager.default.createDirectory(at: url.appendingPathComponent("Contents"), withIntermediateDirectories: true)
    let info: [String: Any] = ["CFBundleIdentifier": "org.keylane.focus.fixture." + name.lowercased(), "CFBundleName": name, "CFBundlePackageType": "APPL"]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: url.appendingPathComponent("Contents/Info.plist"))
    return .init(id: url.path, url: url, title: name, filename: name + ".app")
}
let catalog = ApplicationSettingsCatalog(items: appItems)
controller.prepareSession(); controller.draft.goal = "撰写报告"
let window = LauncherPanel(contentRect: .init(x: 160, y: 150, width: 760, height: 470),
    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
window.isReleasedWhenClosed = false
window.backgroundColor = .windowBackgroundColor
window.appearance = NSAppearance(named: .darkAqua)
window.isMovableByWindowBackground = true
// Match the production launcher's resign-key behavior without its Model or services.
final class PickerWindowDelegate: NSObject, NSWindowDelegate {
    func windowDidResignKey(_ notification: Notification) { (notification.object as? NSWindow)?.orderOut(nil) }
}
let windowDelegate = PickerWindowDelegate(); window.delegate = windowDelegate
final class PickerActions { var primary = 0; var back = 0 }
let actions = PickerActions()
func pump(_ seconds: TimeInterval = 0.12) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
func expect(_ condition: @autoclosure () -> Bool, _ message: String) { precondition(condition(), message); print("PASS " + message) }
func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
func boundary() -> MenuOutsideClickDismissal.BoundaryView? {
    descendants(window.contentView!).compactMap { $0 as? MenuOutsideClickDismissal.BoundaryView }.first { $0.monitoring }
}
func fields() -> [NSTextField] { descendants(window.contentView!).compactMap { $0 as? NSTextField } }
func click(_ point: NSPoint, type: NSEvent.EventType = .leftMouseDown) {
    for kind in [type, type == .rightMouseDown ? .rightMouseUp : .leftMouseUp] {
        NSApp.sendEvent(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: kind == type ? 1 : 0)!)
    }
    pump()
}
func escape() { key(53, "\u{1b}") }
func show<V: View>(_ content: V, scale: CGFloat = 1, outerSubmit: (() -> Void)? = nil, footerSubmit: (() -> Void)? = nil, usesLauncherHost: Bool = false) {
    let root = ZStack(alignment: .bottomTrailing) {
        content
        Button("开始专注") { if let footerSubmit { footerSubmit() } else { actions.primary += 1 } }.buttonStyle(.plain)
            .frame(width: 140, height: 36).padding(10)
    }.modifier(CreationPickerMenuHost())
        .onSubmit { outerSubmit?() }
        .frame(width: 760, height: 470).background(Color(nsColor: .windowBackgroundColor))
        .keylaneTheme(store: theme, backgroundOpacity: 0).environment(\.colorScheme, .dark)
        .scaleEffect(scale).frame(width: 760 * scale, height: 470 * scale)
    window.setContentSize(.init(width: 760 * scale, height: 470 * scale))
    let host: NSHostingView<_> = usesLauncherHost ? LauncherHostingView(rootView: root) : NSHostingView(rootView: root)
    host.sizingOptions = []; host.frame = .init(x: 0, y: 0, width: 760 * scale, height: 470 * scale)
    window.makeFirstResponder(nil)
    window.contentView = host
    if !backgroundOnly && !app.isActive {
        app.activate(ignoringOtherApps: true)
        let deadline = Date().addingTimeInterval(0.35)
        while Date() < deadline {
            if let event = app.nextEvent(matching: .any, until: Date().addingTimeInterval(0.01), inMode: .default, dequeue: true) { app.sendEvent(event) }
        }
    }
    if backgroundOnly {
        // Keep a real drawable/event surface entirely offscreen and behind
        // user windows. The prohibited app cannot activate or take global focus.
        window.setFrameOrigin(.init(x: -20_000, y: -20_000)); window.orderBack(nil)
    } else { window.makeKeyAndOrderFront(nil) }
    pump(0.35)
    host.layoutSubtreeIfNeeded()
}
func sessionForm() -> some View { FocusSessionForm(controller: controller, catalog: catalog, back: { actions.back += 1 }) }
func openTargets() {
    let field = fields().first { $0.placeholderString == "搜索应用、网站或分类…" || $0.placeholderString == "添加…" }!
    if field.currentEditor() != nil {
        // A restored input is intentionally closed until another user action.
        key(125, "\u{F701}")
    } else { window.makeFirstResponder(field); field.selectText(nil) }
    let fieldFrame = field.convert(field.bounds, to: nil)
    pump(0.3)
    let menu = boundary()!
    let menuFrame = menu.convert(menu.bounds, to: nil)
    expect(menuFrame.maxY <= fieldFrame.minY || menuFrame.minY >= fieldFrame.maxY,
           "targets menu does not cover its input (field \(fieldFrame), menu \(menuFrame))")
}
func capture(_ name: String) throws {
    let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let path = output.appendingPathComponent(name + ".png")
    let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    process.arguments = ["-x", "-o", "-l", String(window.windowNumber), path.path]
    if !backgroundOnly { try process.run(); process.waitUntilExit() }
    if backgroundOnly || process.terminationStatus != 0 {
        let view = window.contentView!, bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(to: path)
    }
}
show(sessionForm())
openTargets()
let menu = boundary()!
let menuRect = menu.convert(menu.bounds, to: window.contentView!)
expect(menuRect.height >= 123 && menuRect.width >= 360, "available space below the trigger holds the search header and scrollable results")
expect(window.contentView!.bounds.contains(menuRect), "expanded menu remains inside the launcher")
expect(menu.window === window && (backgroundOnly || window.isKeyWindow), backgroundOnly ? "menu belongs to the offscreen launcher window" : "menu retains the launcher key window instead of opening another panel")
expect(descendants(window.contentView!).compactMap { $0 as? MenuOutsideClickDismissal.BoundaryView }.filter { $0.monitoring }.count == 1,
       "form and launcher share one picker host")
try capture("focus-picker-expanded")
let search = fields().first { $0.currentEditor() != nil }!
let editor = search.currentEditor() as! NSTextView
editor.insertText("example.com", replacementRange: editor.selectedRange()); pump(0.2)
key(36, "\r")
pump(0.2)
expect(controller.draft.websites == ["example.com"] && boundary() != nil, "search and Return add a target while keeping the picker usable")
click(.init(x: 30, y: 220))
expect(boundary() == nil && (backgroundOnly || window.isVisible), "blank-area click closes only the picker")
expect(controller.draft.goal == "撰写报告" && controller.draft.websites == ["example.com"], "outside dismissal retains the Focus draft")
openTargets(); click(.init(x: 680, y: 26))
expect(boundary() == nil && (backgroundOnly || window.isVisible) && actions.primary == 0, "footer click dismisses picker without executing the primary action")
click(.init(x: 680, y: 26))
expect(actions.primary == 1, "footer action remains usable on the next click")
openTargets(); click(.init(x: 28, y: 442))
expect(boundary() == nil && actions.back == 0 && (backgroundOnly || window.isVisible), "back-button click dismisses picker before navigating")
click(.init(x: 28, y: 442)); expect(actions.back == 1, "back button resumes normal behavior after dismissal")
openTargets(); click(.init(x: 30, y: 220), type: .rightMouseDown)
expect(boundary() == nil && (backgroundOnly || window.isVisible), "right-click outside closes the picker without hiding launcher")
openTargets(); escape()
expect(boundary() == nil && (backgroundOnly || window.isVisible), "Escape closes the searchable picker only")
// Mode uses the same shared generic picker, and duration uses the same menu host.
click(.init(x: 380, y: 470 - 206))
expect(boundary() != nil, "generic mode picker uses the shared host")
escape(); expect(boundary() == nil, "generic mode picker dismisses with Escape")
controller.draft.mode = .block
click(.init(x: 380, y: 470 - 206))
key(125, "\u{F701}"); key(36, "\r")
expect(controller.draft.mode == .allow && boundary() == nil, "shared single-choice mode still selects and closes")
click(.init(x: 545, y: 470 - 148))
expect(boundary() != nil && boundary()!.bounds.height >= 300, "duration picker also uses the larger viewport")
escape()
show(FocusCategoryForm(controller: controller, catalog: catalog, back: {}))
let categoryName = fields().first { $0.placeholderString == "为专注分类命名" }!
let categoryNameCenter = categoryName.convert(
    NSPoint(x: categoryName.bounds.midX, y: categoryName.bounds.midY), to: nil)
click(categoryNameCenter)
let categoryEditor = categoryName.currentEditor() as! NSTextView
expect(categoryEditor === window.firstResponder, "shared category name field owns native focus")
categoryEditor.insertText("Shared UI", replacementRange: NSRange(location: 0, length: categoryEditor.string.utf16.count))
pump()
expect(controller.categoryDraft.name == "Shared UI", "shared category name field writes the existing draft")
click(.init(x: 545, y: 470 - 90))
try capture("focus-category-icons")
expect(boundary() != nil, "category icon picker opens")
let icon = boundary()!, iconRect = icon.convert(icon.bounds, to: window.contentView!)
expect(abs(iconRect.width - 230) < 1 && window.contentView!.bounds.contains(iconRect), "icon menu keeps its preferred width inside launcher bounds")
escape()
for scale: CGFloat in [0.9, 1.0, 1.1] {
    show(sessionForm(), scale: scale); openTargets()
    let view = boundary()!, rect = view.convert(view.bounds, to: window.contentView!)
    expect(window.contentView!.bounds.contains(rect) && (backgroundOnly || window.isKeyWindow), "scaled picker fits the launcher at \(scale)")
    click(.init(x: 30 * scale, y: 220 * scale))
    expect(boundary() == nil && (backgroundOnly || window.isVisible) && (backgroundOnly || window.isKeyWindow), "scaled outside click preserves launcher at \(scale)")
}
// Review regression: the surviving inline field must receive typing after
// dismissal, and restoring that focus must not reopen the panel.
func inlineField() -> NSTextField {
    fields().first { $0.placeholderString == "搜索应用、网站或分类…" || $0.placeholderString == "添加…" }!
}
func expectInlineFocus(_ reason: String) {
    expect(boundary() == nil && inlineField().currentEditor() != nil && inlineField().currentEditor() === window.firstResponder,
           reason + ": inline input regains focus without reopening menu")
}
func key(_ code: UInt16, _ characters: String) {
    let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    if backgroundOnly { window.sendEvent(event) } else { NSApp.sendEvent(event) }
    pump()
}
show(sessionForm()); openTargets(); click(.init(x: 30, y: 220)); expectInlineFocus("outside click")
let resumedEditor = inlineField().currentEditor() as! NSTextView
resumedEditor.insertText("typing.example", replacementRange: resumedEditor.selectedRange()); pump()
expect(boundary() != nil, "typing after outside dismissal continues the same target draft")
escape(); expectInlineFocus("Escape")
expect(inlineField().stringValue == "typing.example", "Escape preserves the search draft")
let inlineEditor = inlineField().currentEditor() as! NSTextView
inlineEditor.insertText(".org", replacementRange: inlineEditor.selectedRange()); pump()
expect(boundary() != nil, "typing after Escape reopens a usable menu")
// Native marked text is committed through the same field editor before close.
let composing = window.firstResponder as! NSTextView
composing.setSelectedRange(NSRange(location: 0, length: composing.string.utf16.count))
composing.setMarkedText("学习", selectedRange: NSRange(location: 2, length: 0), replacementRange: composing.selectedRange())
expect(composing.hasMarkedText(), "synthetic IME composition remains owned by the native editor")
composing.unmarkText(); composing.didChangeText(); pump()
escape(); expectInlineFocus("after IME commit")
expect(inlineField().stringValue == "学习", "committed composition survives focus restoration")
controller.categoryDraft = FocusCategory(name: "Synthetic")
show(FocusCategoryForm(controller: controller, catalog: ApplicationSettingsCatalog(items: Array(appItems.prefix(2))), back: {})); openTargets()
click(.init(x: 30, y: 220)); expectInlineFocus("category outside click")
openTargets(); escape(); expectInlineFocus("category Escape")
openTargets()
key(125, "\u{F701}") // Empty query; select the last synthetic application.
key(36, "\r")
expect(controller.categoryDraft.applications.map(\.id) == ["org.keylane.focus.fixture.beta"] && boundary() != nil,
       "Return adds the last app without closing the empty-query menu")
key(36, "\r")
expect(Set(controller.categoryDraft.applications.map(\.id)) == ["org.keylane.focus.fixture.alpha", "org.keylane.focus.fixture.beta"] && boundary() != nil,
       "the next Return adds the remaining app after options shrink")
key(36, "\r")
expect(controller.categoryDraft.applications.count == 2, "Return on an empty option list is harmless")
escape(); expectInlineFocus("after repeated selection")
// Read the real native viewport of the menu, not the enclosing form's ScrollView.
func menuScroll() -> NSScrollView {
    let menu = boundary()!
    let rect = menu.convert(menu.bounds, to: nil)
    return descendants(window.contentView!).compactMap { $0 as? NSScrollView }.first {
        let candidate = $0.convert($0.bounds, to: nil)
        return rect.contains(.init(x: candidate.midX, y: candidate.midY)) && candidate.width <= rect.width + 1
    }!
}
controller.categoryDraft = FocusCategory(name: "Long synthetic list")
show(FocusCategoryForm(controller: controller, catalog: catalog, back: {})); openTargets()
let top = menuScroll().contentView.bounds.minY
for _ in 1..<appItems.count { key(125, "\u{F701}") }
expect(menuScroll().contentView.bounds.minY > top + 100, "keyboard really scrolled beyond the first six options")
key(36, "\r")
expect(controller.categoryDraft.applications.map(\.id) == ["org.keylane.focus.fixture.synthetic-11"],
       "Return adds the visible last option in the long list")
let resetOffset = menuScroll().contentView.bounds.minY
print("MENU_SCROLL_TOP initial=\(top) reset=\(resetOffset)")
expect(abs(resetOffset - top) <= 9,
       "after removing the last option, the highlighted first row is back in the viewport")
key(36, "\r")
expect(controller.categoryDraft.applications.last?.id == "org.keylane.focus.fixture.alpha",
       "the next Return adds the now-visible first row")
let listBounds = menuScroll().convert(menuScroll().bounds, to: nil)
click(.init(x: listBounds.midX, y: listBounds.maxY - 28))
expect(controller.categoryDraft.applications.last?.id == "org.keylane.focus.fixture.beta" && boundary() != nil,
       "mouse activation still selects the first remaining visible row and keeps the menu open")
escape()
// Export final previews with the production session form and menu.
show(sessionForm()); openTargets(); try capture("focus-picker-final")
// Exercise the production extension form renderer with a synthetic snapshot.
func decodeForm<T: Decodable>(multiline: Bool = true) throws -> T {
    let json = """
    {"fields":[
        {"id":"notes","kind":"area","title":"Fixture notes","value":"Draft","autoFocus":true,"observesChange":true,"observesBlur":false},
        {"id":"separator","kind":"separator","observesChange":false,"observesBlur":false},
        {"id":"checked","kind":"checkbox","title":"Fixture checkbox","observesChange":true,"observesBlur":false}
    ]}
    """
    let payload = multiline ? json : json.replacingOccurrences(of: #""area""#, with: #""text""#)
    return try JSONDecoder().decode(T.self, from: Data(payload.utf8))
}
var changedExtensionField: String?
var changedExtensionValue: String?
var extensionSubmits = 0
show(MacOSLauncherExtensionForm(form: try decodeForm(), values: [:],
    change: { id, value in
        changedExtensionField = id
        if let data = try? JSONEncoder().encode(value) {
            changedExtensionValue = try? JSONDecoder().decode(String.self, from: data)
        }
    }, focusChanged: { _, _ in },
    open: { _ in }, submitTextField: { extensionSubmits += 1 },
    selectFiles: { _ in }, clearFiles: { _ in }, selectedFiles: [:]))
let notesInput = descendants(window.contentView!).compactMap { $0 as? NSTextView }
    .first { $0.string == "Draft" }!
expect(notesInput === window.firstResponder, "extension multiline autofocus reaches the native editor")
notesInput.insertText(" revised", replacementRange: NSRange(location: notesInput.string.utf16.count, length: 0))
pump()
expect(changedExtensionField == "notes", "shared multiline editor preserves the extension field callback")
notesInput.setSelectedRange(.init(location: notesInput.string.utf16.count, length: 0))
key(36, "\r")
expect(changedExtensionValue?.hasSuffix("\n") == true && extensionSubmits == 0,
       "extension multiline Return reports a newline without submitting")
show(MacOSLauncherExtensionForm(form: try decodeForm(multiline: false), values: [:],
    change: { _, _ in }, focusChanged: { _, _ in }, open: { _ in },
    submitTextField: { extensionSubmits += 1 }, selectFiles: { _ in },
    clearFiles: { _ in }, selectedFiles: [:]))
expect((window.firstResponder as? NSTextView)?.isFieldEditor == true, "single line receives the native field editor")
key(36, "\r")
expect(extensionSubmits == 1, "single-line Return submits once")
// Exercise actual extension dropdown and tag adapters with stable option values.
// The values arrive from a synthetic snapshot and no extension service is started.
func decodePicker<T: Decodable>(_ kind: String, autoFocus: Bool = false) throws -> T {
    let initial = kind == "tags" ? "[]" : #""first""#
    let json = """
    {"fields":[{"id":"choice","kind":"\(kind)","title":"Synthetic choice","autoFocus":\(autoFocus),
      "value":\(initial),"observesChange":true,"observesBlur":false,
      "options":[{"value":"first","title":"Alpha","group":"One"},
                 {"value":"second","title":"Beta","group":"Two"}]}]}
    """
    return try JSONDecoder().decode(T.self, from: Data(json.utf8))
}
struct PickerDraftFixture<Value, Content: View>: View {
    @State private var values: [String: Value] = [:]
    let content: ([String: Value], @escaping (String, Value) -> Void) -> Content

    var body: some View { content(values, { values[$0] = $1 }) }
}
var pickerEvents: [(String, Data)] = []
var pickerVisibility: [Bool] = []
var pickerFocusEvents: [String?] = []
var pickerSubmitAttempts = 0
func renderPicker(_ kind: String, autoFocus: Bool = false) throws {
    pickerEvents.removeAll()
    pickerVisibility.removeAll()
    pickerFocusEvents.removeAll()
    pickerSubmitAttempts = 0
    show(PickerDraftFixture { values, writeBack in
        MacOSLauncherExtensionForm(form: try! decodePicker(kind, autoFocus: autoFocus), values: values,
            change: { id, value in
                writeBack(id, value)
                if let encoded = try? JSONEncoder().encode(value) { pickerEvents.append((id, encoded)) }
            }, focusChanged: { _, field in pickerFocusEvents.append(field) }, open: { _ in },
            submitTextField: { pickerSubmitAttempts += 1 },
            selectFiles: { _ in }, clearFiles: { _ in }, selectedFiles: [:],
            pickerVisibilityChanged: { pickerVisibility.append($0) })
    }, outerSubmit: { pickerSubmitAttempts += 1 })
}
// Positive control: the same synthetic Return must reach the fixture's
// outer handler when no picker intercepts it.
var unscopedSubmitAttempts = 0
show(TextField("Synthetic submit control", text: .constant("sample")).frame(width: 270),
     outerSubmit: { unscopedSubmitAttempts += 1 })
let submitControl = fields().first { $0.placeholderString == "Synthetic submit control" }!
window.makeFirstResponder(submitControl)
submitControl.selectText(nil)
pump()
key(36, "\r")
expect(unscopedSubmitAttempts == 1, "unscoped Return reaches the fixture outer submit handler")

try renderPicker("dropdown")
click(.init(x: 380, y: 470 - 90))
expect(boundary() != nil, "extension dropdown opens the shared floating menu")
key(125, "\u{F701}") // Selected first; move to the second option.
key(36, "\r")
expect(pickerEvents.count == 1 && pickerEvents[0].0 == "choice" &&
       (try? JSONDecoder().decode(String.self, from: pickerEvents[0].1)) == "second",
       "extension dropdown keyboard selection returns the stable value")
expect(boundary() == nil && pickerVisibility.last == false, "extension dropdown Return dismisses the menu and clears host picker state")
expect(pickerSubmitAttempts == 0, "extension dropdown Return never submits the outer form (attempts: \(pickerSubmitAttempts))")
click(.init(x: 380, y: 470 - 90))
expect(boundary() != nil, "extension dropdown can reopen")
escape()
expect(boundary() == nil && pickerEvents.count == 1 && pickerVisibility.last == false && pickerSubmitAttempts == 0,
       "extension dropdown Escape closes without another change or submit")

try renderPicker("tags")
click(.init(x: 380, y: 470 - 90))
expect(boundary() != nil, "extension tags open the shared floating menu")
key(36, "\r")
expect(pickerEvents.count == 1 && pickerEvents[0].0 == "choice" &&
       (try? JSONDecoder().decode([String].self, from: pickerEvents[0].1)) == ["first"],
       "extension tags keyboard selection returns the stable value")
expect(boundary() != nil, "extension tags retain the menu after selection")
key(125, "\u{F701}")
key(36, "\r")
expect(pickerEvents.last.flatMap { try? JSONDecoder().decode([String].self, from: $0.1) } == ["first", "second"],
       "extension tags retain prior selections and append the next stable ID")
key(126, "\u{F700}")
key(36, "\r")
expect(pickerEvents.last.flatMap { try? JSONDecoder().decode([String].self, from: $0.1) } == ["second"],
       "extension tags toggle a selected ID off without closing")
escape()
expect(boundary() == nil && pickerEvents.count == 3 && pickerVisibility.last == false && pickerSubmitAttempts == 0,
       "extension tags Return and Escape preserve isolation from form submission")
for kind in ["dropdown", "tags"] {
    try renderPicker(kind, autoFocus: true)
    expect(boundary() == nil, kind + " autofocus keeps the option list closed")
    key(49, " ")
    expect(boundary() != nil, kind + " autofocus reaches the actual trigger and Space opens")
    escape()
    expect(boundary() == nil && pickerEvents.isEmpty && pickerSubmitAttempts == 0,
           kind + " Escape dismisses without value change or submit")
    key(125, "\u{F701}")
    expect(boundary() != nil, kind + " restores trigger focus so Down reopens")
    escape()
    expect(pickerFocusEvents == ["choice"], kind + " keeps one SDK field focus across picker editor and dismissals")
}
let idSearchOptions = [
    ResultFilterOption(id: "opaque-17", title: "Alpha", symbol: "", searchID: ""),
    ResultFilterOption(id: "technical-18", title: "Beta", symbol: ""),
]
expect(ResultFilterPanel.matches(idSearchOptions, query: "opaque-17").isEmpty &&
       ResultFilterPanel.matches(idSearchOptions, query: "technical-18").map(\.title) == ["Beta"],
       "search can suppress opaque identity without losing intentional legacy ID matches")
// Synthetic complex fields use caller-owned callbacks. The file test never opens a panel.
func decodeComplexField<T: Decodable>(_ field: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(("{\"fields\":[" + field + "]}").utf8))
}
var secureSubmits = 0
var secureChange = false
show(MacOSLauncherExtensionForm(
    form: try decodeComplexField(#"{"id":"secret","kind":"password","title":"Synthetic password","autoFocus":true,"observesChange":true,"observesBlur":false}"#),
    values: [:], change: { id, _ in secureChange = id == "secret" }, focusChanged: { _, _ in },
    open: { _ in }, submitTextField: { secureSubmits += 1 },
    selectFiles: { _ in }, clearFiles: { _ in }, selectedFiles: [:]))
let secureEditor = window.firstResponder as? NSTextView
expect(secureEditor?.isFieldEditor == true, "shared password field receives a native field editor")
secureEditor?.insertText("fixture", replacementRange: .init(location: 0, length: 0))
pump()
key(36, "\r")
expect(secureChange && secureSubmits == 1, "shared password field writes to its caller and submits once")

var openedFileField: String?
func renderFileField(_ field: String) throws {
    show(MacOSLauncherExtensionForm(form: try decodeComplexField(field), values: [:],
        change: { _, _ in }, focusChanged: { _, _ in }, open: { _ in }, submitTextField: {},
        selectFiles: { openedFileField = $0 }, clearFiles: { _ in }, selectedFiles: [:]))
}
try renderFileField(#"{"id":"file","kind":"file","observesChange":true,"observesBlur":false}"#)
click(.init(x: 525, y: 470 - 90))
expect(openedFileField == nil, "file field without picker declaration has no selection action")
try renderFileField(#"{"id":"file","kind":"file","observesChange":true,"observesBlur":false,"filePicker":{"files":true,"directories":false,"multiple":false}}"#)
click(.init(x: 525, y: 470 - 90))
expect(openedFileField == "file", "shared file field invokes only the caller's selection action")
// Keep one mounted production Form while the guest replaces a focused field.
// The snapshots are local synthetic data and cannot start an extension runtime.
final class DynamicFormFixture: ObservableObject {
    @Published var second = false
    @Published var revealError = false
    var changes: [String] = []
    var focusEvents: [(String?, String?)] = []

    func snapshot<T: Decodable>() -> T {
        let first = #"{"id":"first","kind":"text","title":"First","placeholder":"First field","autoFocus":true,"observesChange":true,"observesBlur":true,"observesFocus":true}"#
        let replacement = #"{"id":"second","kind":"text","title":"Second","placeholder":"Second field","focusRequest":2,"observesChange":true,"observesBlur":true,"observesFocus":true}"#
        let invalid = #"{"id":"first","kind":"text","title":"First","placeholder":"First field","error":"Required","observesChange":true,"observesBlur":true,"observesFocus":true}"#
        let fields = revealError ? invalid + "," + replacement : second ? replacement : first
        return try! JSONDecoder().decode(T.self, from: Data(("{\"fields\":[" + fields + "]}").utf8))
    }
}
struct DynamicFormView: View {
    @ObservedObject var fixture: DynamicFormFixture
    var body: some View {
        MacOSLauncherExtensionForm(form: fixture.snapshot(), values: [:],
            change: { id, _ in fixture.changes.append(id) },
            focusChanged: { from, to in fixture.focusEvents.append((from, to)) },
            open: { _ in }, submitTextField: {}, selectFiles: { _ in },
            clearFiles: { _ in }, selectedFiles: [:], errorRevealRequest: fixture.revealError ? 1 : 0)
    }
}
let dynamic = DynamicFormFixture()
show(DynamicFormView(fixture: dynamic))
let firstDynamic = fields().first { $0.placeholderString == "First field" }!
expect(firstDynamic.currentEditor() === window.firstResponder,
       "dynamic form initially focuses the first field")
dynamic.second = true
pump(0.5)
let secondDynamic = fields().first { $0.placeholderString == "Second field" }!
expect(secondDynamic.currentEditor() === window.firstResponder,
       "dynamic form applies the replacement field focus request")
let secondEditor = secondDynamic.currentEditor() as! NSTextView
secondEditor.insertText("next", replacementRange: .init(location: 0, length: 0))
pump()
expect(dynamic.changes.last == "second",
       "editing the replacement field calls back with its new stable ID")
expect(dynamic.focusEvents.contains { $0.1 == "second" },
       "dynamic form reports focus for the replacement field")
dynamic.revealError = true
pump(0.5)
let invalidDynamic = fields().first { $0.placeholderString == "First field" }!
expect(invalidDynamic.currentEditor() === window.firstResponder,
       "error reveal moves focus to the first invalid field")
expect(dynamic.focusEvents.contains { $0.1 == "first" },
       "error reveal reports the invalid field focus")
// Validate dynamic native draft rows without saving a script or launching a process.
let scripts = ScriptCommandsController(preferences: defaults)
scripts.draft.title = "Synthetic"
scripts.includeArgument = true
scripts.addDraftArgument()
scripts.addDraftArgument()
let removedArgumentID = scripts.draftArgumentIDs[0]
let stableArgumentID = scripts.draftArgumentIDs[1]
scripts.draft.arguments[1].type = .dropdown
scripts.removeDraftArgument(at: 0)
expect(scripts.draftArgumentIndex(id: removedArgumentID) == nil &&
       scripts.draftArgumentIndex(id: stableArgumentID) == 0,
       "script parameter removal preserves the remaining row's identity")
expect(scripts.validatedCreationDraft() == nil &&
       scripts.creationErrorTarget == .argumentChoices(stableArgumentID),
       "script validation targets the remaining dropdown by identity")
show(ScriptCreationPage(controller: scripts, back: {}, cancel: {}))
let previousError = scripts.creationErrorRevision
expect(scripts.validatedCreationDraft() == nil && scripts.creationErrorRevision != previousError,
       "repeated invalid submission produces a new field reveal")
pump(0.5)
let scriptChoices = fields().first { $0.placeholderString == "选项，用英文逗号分隔" }!
expect(scriptChoices.currentEditor() === window.firstResponder,
       "script creation focuses the invalid option input")
scripts.draftChoiceText[0] = "Alpha,Beta"
expect(scripts.validatedCreationDraft()?.arguments.first?.data?.map(\.value) == ["Alpha", "Beta"],
       "corrected script options retain their serialized values")
func decodeDividerForm<T: Decodable>() throws -> T {
    let json = """
    {"fields":[
      {"id":"above","kind":"text","placeholder":"Above divider","autoFocus":false,"observesChange":true,"observesBlur":false},
      {"id":"section","kind":"separator","observesChange":false,"observesBlur":false},
      {"id":"below","kind":"text","placeholder":"Below divider","autoFocus":false,"observesChange":true,"observesBlur":false}
    ]}
    """
    return try JSONDecoder().decode(T.self, from: Data(json.utf8))
}
show(MacOSLauncherExtensionForm(form: try decodeDividerForm(), values: [:], change: { _, _ in },
    focusChanged: { _, _ in }, open: { _ in }, submitTextField: {}, selectFiles: { _ in },
    clearFiles: { _ in }, selectedFiles: [:]))
let aboveDivider = fields().first { $0.placeholderString == "Above divider" }!
let belowDivider = fields().first { $0.placeholderString == "Below divider" }!
let dividerPitch = aboveDivider.convert(aboveDivider.bounds, to: nil).midY
    - belowDivider.convert(belowDivider.bounds, to: nil).midY
expect((55...70).contains(dividerPitch), "separator spacing does not reserve an extra field row")
func showVisualFields(_ fields: String) throws {
    let data = Data(("{\"fields\":[" + fields + "]}").utf8)
    func decode<T: Decodable>() throws -> T { try JSONDecoder().decode(T.self, from: data) }
    show(MacOSLauncherExtensionForm(form: try decode(),
        values: [:], change: { _, _ in }, focusChanged: { _, _ in }, open: { _ in },
        submitTextField: {}, selectFiles: { _ in }, clearFiles: { _ in }, selectedFiles: [:]))
}
try showVisualFields("""
    {"id":"bio","kind":"area","title":"Add Bio","placeholder":"Describe who you are","observesChange":true,"observesBlur":false},
    {"id":"date","kind":"date","title":"Date of Birth","date":{"type":"date"},"observesChange":true,"observesBlur":false},
    {"id":"divider","kind":"separator","observesChange":false,"observesBlur":false},
    {"id":"gender","kind":"dropdown","title":"Gender","value":"female","observesChange":true,"observesBlur":false,
     "options":[{"value":"female","title":"Female","icon":{"source":"👩"}}]},
    {"id":"tags","kind":"tags","value":[],"observesChange":true,"observesBlur":false,
     "options":[{"value":"music","title":"Music","icon":{"source":"🎵"}}]}
    """)
expect(ExtensionPageIcon.isEmojiGlyph("👩") && ExtensionPageIcon.isEmojiGlyph("🎵")
    && !ExtensionPageIcon.isEmojiGlyph("1") && !ExtensionPageIcon.isEmojiGlyph("https://example.invalid/icon.png"),
    "form emoji artwork renders without treating regular text or URLs as emoji")
try capture("extension-form-feedback")
click(.init(x: 380, y: 147))
expect(boundary() != nil, "empty icon-bearing tag picker opens")
try capture("extension-form-tag-menu")
escape()
expect(boundary() == nil, "icon-bearing tag picker dismisses without selecting")
try showVisualFields("""
    {"id":"description","kind":"description","title":"Notifications","info":"We may still send you important notifications about your account and content outside of your preferred notification settings.","observesChange":false,"observesBlur":false},
    {"id":"newsletter","kind":"checkbox","title":"Newsletter","checkboxGroupTitle":"In-app","observesChange":true,"observesBlur":false},
    {"id":"requests","kind":"checkbox","title":"Friends Requests","observesChange":true,"observesBlur":false},
    {"id":"mentions","kind":"checkbox","title":"Mentions","checkboxGroupTitle":"Email","observesChange":true,"observesBlur":false},
    {"id":"events","kind":"checkbox","title":"Events","observesChange":true,"observesBlur":false},
    {"id":"comments","kind":"checkbox","title":"New Comments","observesChange":true,"observesBlur":false}
    """)
try capture("extension-form-notifications")
let calendar = CalendarController(registry: registry, preferences: defaults, authorization: .init(
    check: { false }, request: { _ in preconditionFailure("No permission requests") }, guidance: "Fixture permission"
), readAccess: { .denied })
calendar.prepareDraft()
show(CalendarEventForm(controller: calendar, back: {}))
click(.init(x: 380, y: 322))
expect(boundary() != nil, "calendar picker mounts in the form host")
escape()
expect(boundary() == nil, "calendar picker closes with Escape")
click(.init(x: 380, y: 142))
expect(boundary() != nil, "calendar duration opens the shared search menu")
try capture("calendar-duration-feedback")
let durationInput = fields().first { $0.placeholderString?.hasPrefix("输入时长") == true }!
let durationEditor = durationInput.currentEditor() as! NSTextView
durationEditor.insertText("1:30", replacementRange: durationEditor.selectedRange())
pump()
key(36, "\r")
expect(calendar.draft.end.timeIntervalSince(calendar.draft.start) == 90 * 60 && boundary() == nil,
       "calendar duration accepts a typed duration and updates only the draft end")
click(.init(x: 380, y: 142))
expect(boundary() != nil, "calendar duration can reopen")
escape()
expect(boundary() == nil && calendar.draft.end.timeIntervalSince(calendar.draft.start) == 90 * 60,
       "calendar duration Escape leaves the draft intact")
// Real CalendarEventForm with a synthetic draft and disabled EventKit access.
var calendarSubmitAttempts = 0
calendar.draft.title = "Synthetic reminder"
calendar.draft.reminderMinutes = [30]
show(CalendarEventForm(controller: calendar, back: {}), outerSubmit: { calendarSubmitAttempts += 1 })
let calendarScroll = descendants(window.contentView!).compactMap { $0 as? NSScrollView }.first!
let clip = calendarScroll.contentView
clip.scroll(to: .init(x: clip.bounds.minX, y: clip.bounds.minY + 120))
calendarScroll.reflectScrolledClipView(clip)
pump()
func openReminder() {
    for y in stride(from: 150, through: 100, by: -5) {
        click(.init(x: 380, y: CGFloat(y)))
        if fields().contains(where: { $0.placeholderString == "搜索提醒时间…" }) { return }
        if boundary() != nil { escape() }
    }
    preconditionFailure("The calendar reminder picker should be visible after scrolling")
}
openReminder()
expect(boundary() != nil, "calendar reminder opens the shared searchable picker")
let reminderInput = fields().first { $0.placeholderString == "搜索提醒时间…" }!
let reminderEditor = reminderInput.currentEditor() as! NSTextView
reminderEditor.insertText("提前 5 分钟", replacementRange: reminderEditor.selectedRange())
pump()
key(36, "\r")
expect(calendar.draft.reminderMinutes == [5, 30] && boundary() != nil && calendarSubmitAttempts == 0,
       "calendar reminder Return adds only the selected draft value, not an outer submit")
escape()
expect(boundary() == nil && calendar.draft.reminderMinutes == [5, 30] && calendarSubmitAttempts == 0,
       "calendar reminder Escape closes without modifying the draft or submitting")
openReminder()
let reopenedReminder = fields().first { $0.placeholderString == "搜索提醒时间…" }!
expect(reopenedReminder.currentEditor() != nil, "calendar reminder reopens with a local search editor")
escape()
if ProcessInfo.processInfo.environment["KEYLANE_FOCUS_STOP_AFTER_PICKER_PAIR"] == "1" {
    print("PASS paired picker regression completed")
    return 0
}
let dynamicPlan = try DynamicTemplate(#"{argument name=first default=start} {argument name=mode options="Alpha, Beta"} {argument name=last default=end}"#).plan()
var dynamicValues: [String: String] = [:]
var dynamicSubmits = 0
var dynamicCancels = 0
show(DynamicArgumentsForm(title: "Synthetic command", arguments: dynamicPlan.arguments,
    values: Binding(get: { dynamicValues }, set: { dynamicValues = $0 }), error: nil,
    back: { dynamicCancels += 1 }, submit: { dynamicSubmits += 1 }))
expect(fields().first { $0.placeholderString == "start" }?.currentEditor() != nil,
       "dynamic arguments starts on the text field and shows an independent prompt")
key(36, "\r")
key(49, " ")
expect(boundary() != nil && dynamicSubmits == 0,
       "dynamic text Return focuses the shared choice trigger without submitting")
escape()
expect(boundary() == nil && dynamicCancels == 0,
       "dynamic picker Escape closes only the picker")
key(49, " ")
expect(boundary() != nil, "dynamic picker trigger regains focus after Escape")
key(125, "\u{F701}")
key(36, "\r")
expect(dynamicValues[dynamicPlan.arguments[1].id] == "Alpha" && dynamicSubmits == 0 && boundary() == nil,
       "dynamic picker Return chooses the stable option without submitting")
let finalArgumentField = fields().first { $0.placeholderString == "end" }!
window.makeFirstResponder(finalArgumentField)
finalArgumentField.selectText(nil)
pump()
key(36, "\r")
expect(dynamicSubmits == 1, "dynamic final text Return submits once")
// The existing compact root input and run page now share the same dropdown.
final class ScriptPickerDraft: ObservableObject {
    @Published var value = "1"
    @Published var open: String?
}
struct ScriptPickerFixture: View {
    @ObservedObject var draft: ScriptPickerDraft
    let compact: Bool

    var body: some View {
        LauncherCreationForm(back: {}) { EmptyView() } fields: {
            LauncherCreationField("模式") {
                ScriptArgumentInput(argument: .init(type: .dropdown, placeholder: "运行模式",
                    data: [.init(title: "Strict", value: "1"), .init(title: "Loose", value: "0")]),
                    id: compact ? "root-script-fixture" : "detail-script-fixture", value: $draft.value,
                    openPicker: $draft.open, inSearchBar: compact, focusOnAppear: true)
            }
        }
    }
}
for compact in [true, false] {
    let draft = ScriptPickerDraft()
    var submissions = 0
    show(ScriptPickerFixture(draft: draft, compact: compact), outerSubmit: { submissions += 1 })
    key(49, " ")
    expect(boundary() != nil && draft.open != nil, "script runtime mode opens via common focused control (compact: \(compact))")
    escape()
    expect(draft.value == "1" && draft.open == nil && submissions == 0, "Esc preserves script arguments")
    key(125, "\u{F701}")
    let search = fields().first { $0.placeholderString == "搜索…" }!
    let editor = search.currentEditor() as! NSTextView
    editor.insertText("0", replacementRange: editor.selectedRange())
    pump()
    key(36, "\r")
    expect(draft.value == "0" && draft.open == nil && submissions == 0,
           "script runtime Return selects its exact value without running")
}
let noopRetry = {}
let downloadLoading = DownloadsResultPlaceholder(scanning: true, scanError: "", operationError: "", scanWarning: "", retry: noopRetry)
let downloadFailed = DownloadsResultPlaceholder(scanning: false, scanError: "读取失败样本", operationError: "", scanWarning: "", retry: noopRetry)
let downloadEmpty = DownloadsResultPlaceholder(scanning: false, scanError: "", operationError: "", scanWarning: "暂存架不可用样本", retry: noopRetry)
expect(downloadLoading.status.kind == .loading && downloadFailed.status.kind == .failure && downloadFailed.status.action != nil &&
       downloadEmpty.status.kind == .empty && downloadEmpty.status.message == "暂存架不可用样本",
       "downloads distinguishes reading, read failures with retry, and empty results with a separate warning")
// Both production entry adapters, the actual field, and the launcher submit gate.
// Only the command receiver and clipboard effect are replaced with counters.
let slugify = MacOSReviewedRaycastCommand.entry(forCommandID: "extension:raycast:unreadablename/slugify/slugify")!
expect(slugify.mode == .noView && slugify.argumentNames == ["strict"], "uses reviewed store Slugify, not a developer example")
for entry in ["root search", "store detail Run"] {
    var calls: [[String: String]] = []
    var clipboardWrites = 0
    let receive: ([String]) -> Void = { args in
        guard let named = slugify.namedArguments(args) else { preconditionFailure("Invalid reviewed arguments") }
        calls.append(named)
        clipboardWrites += 1 // Synthetic guest's mock clipboard write; no NSPasteboard.
    }
    let form = (entry == "root search"
        ? ReviewedExtensionArgumentForm.search(title: "Slugify", command: slugify, submit: receive)
        : ReviewedExtensionArgumentForm.store(title: "Slugify", command: slugify, submit: receive))!
    final class SlugifyDraft: ObservableObject {
        @Published var value: String
        @Published var open = false
        init(_ value: String) { self.value = value }
    }
    struct SlugifyFormFixture: View {
        @ObservedObject var draft: SlugifyDraft
        let form: LauncherAction.ArgumentForm
        var body: some View {
            LauncherCreationForm(back: {}) {
                Text(form.title)
            } fields: {
                LauncherCommandArgumentChoiceField(target: form, selection: $draft.value, open: $draft.open)
            }
        }
    }
    let draft = SlugifyDraft(form.initialValue)
    let submit = { try! form.submitIfReady(text: draft.value, pickerOpen: draft.open) }
    show(SlugifyFormFixture(draft: draft, form: form), outerSubmit: submit, footerSubmit: submit)
    func searchMode(_ query: String) {
        // Present with keyboard/menu events in a real offscreen host; never open the running app.
        draft.open = true
        pump(0.3)
        expect(boundary() != nil && draft.open, entry + ": command argument menu opens")
        let search = fields().first { $0.placeholderString == "搜索…" }!
        let editor = search.currentEditor() as! NSTextView
        editor.insertText(query, replacementRange: editor.selectedRange())
        pump()
    }
    expect(draft.value == "1", entry + ": starts at strict without running")
    searchMode("0")
    submit()
    expect(calls.isEmpty && clipboardWrites == 0, entry + ": outer submit is gated while menu is open")
    escape()
    expect(!draft.open && boundary() == nil && draft.value == "1" && calls.isEmpty && clipboardWrites == 0,
           entry + ": Escape closes without changing draft, running, or copying")
    searchMode("0")
    key(36, "\r")
    expect(draft.value == "0" && !draft.open && boundary() == nil && calls.isEmpty && clipboardWrites == 0,
           entry + ": Return selects 0 and dismisses without running or copying")
    searchMode("1")
    key(36, "\r")
    expect(draft.value == "1" && !draft.open && boundary() == nil && calls.isEmpty && clipboardWrites == 0,
           entry + ": numeric search 1 selects strict value 1 without running or copying")
    searchMode("非严格")
    key(36, "\r")
    expect(draft.value == "0" && !draft.open && calls.isEmpty && clipboardWrites == 0,
           entry + ": localized title still selects non-strict without running")
    click(.init(x: 680, y: 26))
    expect(calls == [["strict": "0"]] && clipboardWrites == 1,
           entry + ": explicit confirmation dispatches exactly one reviewed argument and one mock write")
}

if ProcessInfo.processInfo.environment["KEYLANE_FOCUS_STOP_AFTER_STORE_ARGUMENTS"] == "1" {
    window.close(); registry.shutdown(); defaults.removePersistentDomain(forName: suite)
    try? FileManager.default.removeItem(at: directory)
    print("PASS reviewed store argument regression completed")
    return 0
}
// The marker follows the rendered button without taking its mouse events,
// as in the launcher click fixture.
final class ConfirmationMarker: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
struct ConfirmationProbe: NSViewRepresentable {
    let id: String
    func makeNSView(context: Context) -> NSView {
        let view = ConfirmationMarker()
        view.identifier = .init(id)
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}
final class ConfirmationCounts { var accepted = 0; var cancelled = 0 }
struct ConfirmationFixture: View {
    let counts: ConfirmationCounts
    var leading: CGFloat = 200
    @State private var presented = true

    var body: some View {
        if presented {
            LauncherConfirmationContent(title: "删除测试记录？", message: "仅用于离屏测试。",
                cancelTitle: "取消", acceptTitle: "删除", destructive: true, emphasizesAccept: true,
                cancel: { counts.cancelled += 1; presented = false },
                accept: { counts.accepted += 1; presented = false }) {
                Image(systemName: "exclamationmark.circle")
            } details: {
                EmptyView()
            }
            .layout { control in
                ConfirmationProbe(id: control == .cancel ? "cancel" : "delete")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.top, 90).padding(.leading, leading)
        }
    }
}
func confirmationCenter(_ id: String, stage: String) -> NSPoint {
    let host = window.contentView!
    let markers = descendants(host).compactMap { $0 as? ConfirmationMarker }
        .filter { $0.identifier?.rawValue == id }
    expect(markers.count == 1, stage + ": one current " + id + " marker")
    let marker = markers[0]
    let rect = marker.convert(marker.bounds, to: nil)
    let point = NSPoint(x: rect.midX, y: rect.midY)
    let local = host.convert(point, from: nil)
    let hit = host.hitTest(local)
    print("CONFIRMATION_HIT \(stage) \(id): rect=\(rect), hitHost=\(hit === host), key=\(window.isKeyWindow)")
    expect(marker.window === window && !rect.isEmpty && host.bounds.contains(local) &&
           hit != nil && hit !== marker && host.acceptsFirstMouse(for: nil),
           stage + ": measured " + id + " center belongs to the active content host")
    return point
}
let freshConfirmation = ConfirmationCounts()
show(ConfirmationFixture(counts: freshConfirmation), usesLauncherHost: true)
key(36, "\r")
expect(freshConfirmation.accepted == 0 && freshConfirmation.cancelled == 0,
       "bare Return does not approve or reject the shared confirmation")
try capture("launcher-confirmation")
click(confirmationCenter("delete", stage: "fresh"))
expect(freshConfirmation.accepted == 1 && freshConfirmation.cancelled == 0,
       "fresh confirmation accepts exactly once on explicit mouse click")

let reopenedConfirmation = ConfirmationCounts()
show(ConfirmationFixture(counts: reopenedConfirmation), usesLauncherHost: true)
let originalDeleteCenter = confirmationCenter("delete", stage: "before cancel")
click(confirmationCenter("cancel", stage: "before cancel"))
expect(reopenedConfirmation.cancelled == 1 && reopenedConfirmation.accepted == 0,
       "confirmation cancel dispatches only its callback")
expect(!descendants(window.contentView!).contains { $0 is ConfirmationMarker }, "cancel removes the current prompt")
// Simulate the caller reopening at a different origin. Re-measure the button.
show(ConfirmationFixture(counts: reopenedConfirmation, leading: 325), usesLauncherHost: true)
key(36, "\r")
expect(reopenedConfirmation.cancelled == 1 && reopenedConfirmation.accepted == 0,
       "bare Return does not approve or reject the reopened confirmation")
let reopenedDeleteCenter = confirmationCenter("delete", stage: "after reopen")
expect(abs(reopenedDeleteCenter.x - originalDeleteCenter.x) > 100, "reopened confirmation uses new button geometry")
click(reopenedDeleteCenter)
expect(reopenedConfirmation.cancelled == 1 && reopenedConfirmation.accepted == 1 && freshConfirmation.accepted == 1,
       "reopened confirmation accepts exactly once on explicit mouse click")
var feedbackPrimary = 0
var feedbackSecondary = 0
show(LauncherFeedbackCard(title: "任务已完成", kind: .message(.success), message: "固定样板。",
    primary: .init(title: "重试", perform: { feedbackPrimary += 1 }),
    secondary: .init(title: "关闭", perform: { feedbackSecondary += 1 }))
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .padding(.top, 90).padding(.leading, 200))
expect(feedbackPrimary == 0 && feedbackSecondary == 0, "presenting feedback does not invoke either action")
try capture("launcher-feedback")
click(.init(x: 237, y: 309))
expect(feedbackPrimary == 1 && feedbackSecondary == 0, "feedback primary action dispatches only its callback")
click(.init(x: 294, y: 309))
expect(feedbackPrimary == 1 && feedbackSecondary == 1, "feedback secondary action dispatches independently")
let previewState = ThemePreviewState()
previewState.formChoice = "Banana"
previewState.formText = "Isolated theme sample"
let dark = ThemeDefinition.builtins.first { $0.appearance == .dark }!
let light = ThemeDefinition.builtins.first { $0.appearance == .light }!
for (definition, label) in [(dark, "dark"), (light, "light")] {
    show(ThemePreview(theme: definition, state: previewState))
    let launchThemeHost = window.contentView!
    expect(abs(launchThemeHost.bounds.width - 760) < 0.5, "theme preview retains its launcher viewport at \(label)")
    try capture("launcher-component-preview-" + label)
}
expect(previewState.formChoice == "Banana" && previewState.formText == "Isolated theme sample",
       "switching preview appearance keeps draft sample values")
previewState.notice("Sample action")
expect(previewState.feedback?.message == "Sample action", "preview action appears only in the injected preview state")
window.close(); registry.shutdown(); defaults.removePersistentDomain(forName: suite)
try? FileManager.default.removeItem(at: directory)
print("FOCUS_PICKER_UI_PASS")

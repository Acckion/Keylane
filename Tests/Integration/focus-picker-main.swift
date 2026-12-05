// Actual production form, host and panel with isolated data. No Model/Delegate,
// services, real browser, system Focus, application blocking or permission request.
setbuf(stdout, nil)
let app = NSApplication.shared
app.setActivationPolicy(.accessory); app.finishLaunching()
let directory = FileManager.default.temporaryDirectory.appendingPathComponent("FocusPicker-" + UUID().uuidString)
let suite = "org.keylane.focus.picker." + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
let registry = MenuBarRegistry(preferences: defaults)
let controller = FocusController(registry: registry, defaults: defaults, directory: directory,
    authorization: .init(check: { false }, request: { _ in preconditionFailure("No permission requests") }, guidance: "Fixture"),
    observeSystemFocus: false)
let theme = ThemeStore(defaults: defaults)
let catalog = ApplicationSettingsCatalog(items: [
    .init(id: "/System/Applications/Notes.app", url: URL(fileURLWithPath: "/System/Applications/Notes.app"), title: "备忘录", filename: "Notes.app"),
    .init(id: "/System/Applications/Calendar.app", url: URL(fileURLWithPath: "/System/Applications/Calendar.app"), title: "日历", filename: "Calendar.app")
])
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
func escape() {
    NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
    pump()
}
func show<V: View>(_ content: V, scale: CGFloat = 1) {
    let root = ZStack(alignment: .bottomTrailing) {
        content
        Button("开始专注") { actions.primary += 1 }.buttonStyle(.plain)
            .frame(width: 140, height: 36).padding(10)
    }.modifier(CreationPickerMenuHost())
        .frame(width: 760, height: 470).background(Color(nsColor: .windowBackgroundColor))
        .keylaneTheme(store: theme, backgroundOpacity: 0).environment(\.colorScheme, .dark)
        .scaleEffect(scale).frame(width: 760 * scale, height: 470 * scale)
    window.setContentSize(.init(width: 760 * scale, height: 470 * scale))
    let host = NSHostingView(rootView: root)
    host.sizingOptions = []; host.frame = .init(x: 0, y: 0, width: 760 * scale, height: 470 * scale)
    window.makeFirstResponder(nil)
    window.contentView = host
    if !app.isActive {
        app.activate(ignoringOtherApps: true)
        let deadline = Date().addingTimeInterval(0.35)
        while Date() < deadline {
            if let event = app.nextEvent(matching: .any, until: Date().addingTimeInterval(0.01), inMode: .default, dequeue: true) { app.sendEvent(event) }
        }
    }
    window.makeKeyAndOrderFront(nil); pump(0.35)
    host.layoutSubtreeIfNeeded()
}
func sessionForm() -> some View { FocusSessionForm(controller: controller, catalog: catalog, back: { actions.back += 1 }) }
func openTargets() {
    let field = fields().first { $0.placeholderString == "搜索应用、网站或分类…" || $0.placeholderString == "添加…" }!
    window.makeFirstResponder(field); field.selectText(nil); pump(0.3)
    expect(boundary() != nil, "targets menu opens in the existing launcher window")
}
func capture(_ name: String) throws {
    let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let path = output.appendingPathComponent(name + ".png")
    let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    process.arguments = ["-x", "-o", "-l", String(window.windowNumber), path.path]
    try process.run(); process.waitUntilExit()
    if process.terminationStatus != 0 {
        let view = window.contentView!, bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(to: path)
    }
}
show(sessionForm())
openTargets()
let menu = boundary()!
let menuRect = menu.convert(menu.bounds, to: window.contentView!)
expect(menuRect.height >= 320 && menuRect.width >= 360, "standard launcher exposes six full rows and a search header")
expect(window.contentView!.bounds.contains(menuRect), "expanded menu remains inside the launcher")
expect(menu.window === window && window.isKeyWindow, "menu retains the launcher key window instead of opening another panel")
expect(descendants(window.contentView!).compactMap { $0 as? MenuOutsideClickDismissal.BoundaryView }.filter { $0.monitoring }.count == 1,
       "form and launcher share one picker host")
try capture("focus-picker-expanded")
let search = fields().first { $0.currentEditor() != nil }!
let editor = search.currentEditor() as! NSTextView
editor.insertText("example.com", replacementRange: editor.selectedRange()); pump(0.2)
NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
    windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
pump(0.2)
expect(controller.draft.websites == ["example.com"] && boundary() != nil, "search and Return add a target while keeping the picker usable")
click(.init(x: 30, y: 220))
expect(boundary() == nil && window.isVisible, "blank-area click closes only the picker")
expect(controller.draft.goal == "撰写报告" && controller.draft.websites == ["example.com"], "outside dismissal retains the Focus draft")
openTargets(); click(.init(x: 680, y: 26))
expect(boundary() == nil && window.isVisible && actions.primary == 0, "footer click dismisses picker without executing the primary action")
click(.init(x: 680, y: 26))
expect(actions.primary == 1, "footer action remains usable on the next click")
openTargets(); click(.init(x: 28, y: 442))
expect(boundary() == nil && actions.back == 0 && window.isVisible, "back-button click dismisses picker before navigating")
click(.init(x: 28, y: 442)); expect(actions.back == 1, "back button resumes normal behavior after dismissal")
openTargets(); click(.init(x: 30, y: 220), type: .rightMouseDown)
expect(boundary() == nil && window.isVisible, "right-click outside closes the picker without hiding launcher")
openTargets(); escape()
expect(boundary() == nil && window.isVisible, "Escape closes the searchable picker only")
// Mode uses the same shared generic picker, and duration uses the same menu host.
click(.init(x: 380, y: 470 - 206))
expect(boundary() != nil, "generic mode picker uses the shared host")
escape(); expect(boundary() == nil, "generic mode picker dismisses with Escape")
click(.init(x: 545, y: 470 - 148))
expect(boundary() != nil && boundary()!.bounds.height >= 300, "duration picker also uses the larger viewport")
escape()
show(FocusCategoryForm(controller: controller, catalog: catalog, back: {}))
click(.init(x: 545, y: 470 - 90))
try capture("focus-category-icons")
expect(boundary() != nil, "category icon picker opens")
let icon = boundary()!, iconRect = icon.convert(icon.bounds, to: window.contentView!)
expect(abs(iconRect.width - 230) < 1 && window.contentView!.bounds.contains(iconRect), "icon menu keeps its preferred width inside launcher bounds")
escape()
for scale: CGFloat in [0.9, 1.0, 1.1] {
    show(sessionForm(), scale: scale); openTargets()
    let view = boundary()!, rect = view.convert(view.bounds, to: window.contentView!)
    expect(window.contentView!.bounds.contains(rect) && window.isKeyWindow, "scaled picker fits the launcher at \(scale)")
    click(.init(x: 30 * scale, y: 220 * scale))
    expect(boundary() == nil && window.isVisible && window.isKeyWindow, "scaled outside click preserves launcher at \(scale)")
}
// Export final previews with the production session form and menu.
show(sessionForm()); openTargets(); try capture("focus-picker-final")
window.close(); registry.shutdown(); defaults.removePersistentDomain(forName: suite)
try? FileManager.default.removeItem(at: directory)
print("FOCUS_PICKER_UI_PASS")

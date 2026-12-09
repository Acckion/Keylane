import SwiftUI
import AppKit
import KeylaneCore

// Inert dependencies: exercise the production bar without services or user data.
final class Registry {
    func isRegisteredCommandEnabled(_ id: CommandID) -> Bool { true }
}
final class Model {
    enum Origin { case search }
    let launcherModules: Registry? = Registry()
    var calls: [CommandID] = []
    func runCommand(_ id: CommandID, origin: Origin, usageKey: String) { calls.append(id) }
}
func pump(_ seconds: TimeInterval) {
    RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds))
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let model = Model()
let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 760, height: 61),
                      styleMask: [.borderless], backing: .buffered, defer: false)
window.isReleasedWhenClosed = false
window.isOpaque = false; window.backgroundColor = .clear
let hosting = NSHostingView(rootView:
    CompactLauncherBar(model: model, separation: 1, interactive: true) {
        TextField("搜索应用、文件和命令…", text: .constant(""))
            .textFieldStyle(.plain).padding(.horizontal, 19).frame(height: 61)
    }
    .background { LauncherGlassSurface(separation: 1, interactive: true, height: VisualStyle.launcherTopInset) }
    .frame(width: VisualStyle.launcherWidth, height: VisualStyle.launcherExpandedHeight, alignment: .top))
hosting.sizingOptions = []
let compactHost = LauncherGlassHostView(content: hosting,
    canvasSize: NSSize(width: VisualStyle.launcherWidth, height: VisualStyle.launcherExpandedHeight), includesGlass: false)
window.contentView = compactHost
window.makeKeyAndOrderFront(nil)
pump(0.2)
for (index, shortcut) in CompactLauncherShortcut.allCases.enumerated() {
    let radius = CompactLauncherButtonGeometry.diameter / 2
    let center = CGPoint(x: CompactLauncherButtonGeometry.offset(for: index) + radius, y: radius)
    for dx in [-radius + 3, 0, radius - 3] {
        let point = CGPoint(x: center.x + dx, y: center.y)
        precondition(CompactLauncherButtonGeometry.shortcut(at: point) == shortcut)
        let before = model.calls.count
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            window.sendEvent(event)
        }
        pump(0.03)
        precondition(model.calls.count == before + 1 && model.calls.last == shortcut.id,
                     "Full circle click failed: \(shortcut), \(dx)")
    }
}
precondition(CompactLauncherButtonGeometry.shortcut(at: CGPoint(x: 0, y: 0)) == nil)
window.orderOut(nil)
print("PASS production compact bar: 9 center/rim clicks, ordered destinations, inert services")

// Verify the actual rendered window, not just a geometry predicate: theme fills
// must stop at each surface, including with Reduce Transparency enabled.
let domain = "org.keylane.compact-theme-test." + UUID().uuidString
let defaults = UserDefaults(suiteName: domain)!
defer { defaults.removePersistentDomain(forName: domain) }
let store = ThemeStore(defaults: defaults)
func bitmap<V: View>(_ content: V, height: CGFloat) -> NSBitmapImageRep {
    let host = NSHostingView(rootView: content)
    host.sizingOptions = []
    window.setContentSize(NSSize(width: 760, height: height))
    window.contentView = host; host.frame = NSRect(x: 0, y: 0, width: 760, height: height)
    window.makeKeyAndOrderFront(nil); pump(0.15); host.layoutSubtreeIfNeeded()
    // Layer caching omits native glass composition. Capture only this fixture's
    // WindowServer surface, including alpha, even if another app is in front.
    let path = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("keylane-compact-" + UUID().uuidString + ".png")
    defer { try? FileManager.default.removeItem(at: path) }
    let capture = Process(); capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), path.path]
    try! capture.run(); capture.waitUntilExit()
    precondition(capture.terminationStatus == 0, "Fixture window capture failed")
    let image = NSBitmapImageRep(data: try! Data(contentsOf: path))!

    return image
}
func color(_ image: NSBitmapImageRep, _ x: CGFloat, _ y: CGFloat, height: CGFloat = 61) -> NSColor {
    image.colorAt(x: Int(x / 760 * CGFloat(image.pixelsWide)), y: Int(y / height * CGFloat(image.pixelsHigh)))!.usingColorSpace(.sRGB)!
}
for theme in [ThemeDefinition.builtins[0], ThemeDefinition.builtins[1], ThemeDefinition.builtins[2], ThemeDefinition.builtins[4]] {
    try store.assign(theme.id)
    let scheme: ColorScheme = theme.appearance == .dark ? .dark : .light
    window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    do {
        let view = CompactLauncherBar(model: model, separation: 1, interactive: true) { Color.clear }
            .background { LauncherGlassSurface(separation: 1, interactive: true, height: 61) }
            .keylaneTheme(store: store, backgroundOpacity: 0)
            .environment(\.colorScheme, scheme)
        let image = bitmap(view, height: 61)
        let geometry = CompactLauncherButtonGeometry.self
        let midline = geometry.diameter / 2
        let halfGap = (geometry.pitch - geometry.diameter) / 2
        for index in CompactLauncherShortcut.allCases.indices {
            let x = geometry.offset(for: index) - halfGap
            // The closest edges meet at the midline, where a glass bridge is most visible.
            for y: CGFloat in [8, midline] {
                precondition(color(image, x, y).alphaComponent < 0.05,
                             "Compact gap became opaque: \(theme.name), (\(x), \(y))")
            }
        }
        if !theme.usesSystemMaterial {
            for x: CGFloat in [150, 591.5, 660.5, 729.5] {
                precondition(color(image, x, 30.5).alphaComponent > 0.8, "Themed compact surface disappeared")
            }
        }
        let before = model.calls.count
        for index in CompactLauncherShortcut.allCases.indices {
            let point = CGPoint(x: CompactLauncherButtonGeometry.offset(for: index) + 30.5, y: 30.5)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
            }
        }
        pump(0.03)
        precondition(model.calls.count == before + 3, "Themed compact shortcuts lost clickability")
    }
    for reduced in [false, true] {
        let capsule = bitmap(CompactLauncherMaterial(shape: Capsule(), width: 760, height: 61, reduceTransparency: reduced)
            .environment(\.keylaneTheme, theme).environment(\.colorScheme, scheme), height: 61)
        let circle = bitmap(CompactLauncherMaterial(shape: Circle(), width: 61, height: 61, reduceTransparency: reduced)
            .frame(width: 760, height: 61, alignment: .leading)
            .environment(\.keylaneTheme, theme).environment(\.colorScheme, scheme), height: 61)
        precondition(color(capsule, 2, 2).alphaComponent < 0.05 && color(circle, 2, 2).alphaComponent < 0.05,
                     "Compact material escaped its shape")
        if !theme.usesSystemMaterial {
            precondition(color(capsule, 380, 30.5).alphaComponent > 0.8 && color(circle, 30.5, 30.5).alphaComponent > 0.8,
                         "Theme fill disappeared with reduced transparency=\(reduced)")
        }
    }
    if !theme.usesSystemMaterial {
        for opacity: CGFloat in [0, 0.5, 1] {
            let image = bitmap(Color.clear.frame(width: 760, height: 470)
                .keylaneTheme(store: store, backgroundOpacity: opacity).environment(\.colorScheme, scheme), height: 470)
            let alpha = color(image, 380, 235, height: 470).alphaComponent
            let expected = try ThemeRGBA(theme.background.color).alpha * Double(opacity)
            precondition(abs(alpha - expected) < 0.03, "Expanded theme no longer follows backdrop reveal")
        }
    }
}
// Snapshot the actual shared surface across the handoff and at full height.
// Check a clear corner and continuous fill down the center of the material.
for height: CGFloat in [61, 90, 210, 470] {
    let image = bitmap(LauncherGlassSurface(separation: 0, interactive: false, height: height)
        .environment(\.keylaneTheme, ThemeDefinition.builtins[2]), height: height)
    precondition(color(image, 2, 2, height: height).alphaComponent < 0.05)
    for fraction: CGFloat in [0.25, 0.5, 0.75] {
        precondition(color(image, 380, height * fraction, height: height).alphaComponent > 0.8,
                     "Launcher surface lost its fill while growing")
    }
}
window.orderOut(nil)
print("PASS compact theme backgrounds: default dark/light, harbor/forest, transparent gaps, visible surfaces, clickable shortcuts, reduced transparency, and expanded reveal")


// Replay the same native window-height steps through both hosting arrangements.
// A fixed canvas must retain its size and top anchor, while the real window and glass resize.
struct ResizeFixture: View {
    var body: some View {
        ScrollView {
            LazyVStack {
                ForEach(0..<300) { index in
                    Label("Synthetic result \(index)", systemImage: "doc")
                        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                }
            }
        }
    }
}
func compareViewport(fixed: Bool, scale: CGFloat) {
    let width = VisualStyle.launcherWidth * scale
    let height = VisualStyle.launcherExpandedHeight * scale
    let fixtureWindow = NSWindow(contentRect: NSRect(x: 100, y: 100, width: width, height: height),
                                 styleMask: [.borderless], backing: .buffered, defer: false)
    let content = NSHostingView(rootView: ResizeFixture())
    content.sizingOptions = []
    let host = LauncherGlassHostView(content: content,
        canvasSize: fixed ? NSSize(width: width, height: height) : nil, includesGlass: !fixed)
    fixtureWindow.contentView = host
    fixtureWindow.orderFront(nil)
    defer { fixtureWindow.orderOut(nil) }
    let original = fixtureWindow.frame
    var proposals: Set<CGFloat> = []
    for step in Array(0...30) + Array((0..<30).reversed()) {
        let visible = (61 + CGFloat(step) * 409 / 30) * scale
        fixtureWindow.setFrame(NSRect(x: original.minX, y: original.maxY - visible, width: width, height: visible), display: false)
        host.layoutSubtreeIfNeeded()
        let canvas = content.convert(content.bounds, to: host)
        precondition(abs(canvas.maxY - host.bounds.maxY) < 1, "canvas top drifted during resize")
        if !fixed { precondition(abs(host.glass.frame.height - host.bounds.height) < 1, "native glass did not track window") }
        else { precondition(host.glass.superview == nil, "Launcher unexpectedly mounted a second glass surface") }
        precondition(abs(host.bounds.height - visible) < 1, "window hit bounds did not track resize")
        if fixed {
            let input = host.subviews.compactMap { $0 as? LauncherInputBacking }.first!
            precondition(input.isHidden == (host.bounds.height <= 61 * scale + 0.5),
                         "Only the expanded window should have a continuous input backing")
            precondition(abs(input.frame.height - host.bounds.height) < 1 &&
                         input.layer?.cornerRadius == VisualStyle.launcherTopInset / 2 * scale &&
                         (input.layer?.backgroundColor?.alpha ?? 0) > 0,
                         "Native input pixels must follow the visible glass and scale")
            precondition(input.hitTest(.init(x: input.bounds.midX, y: input.bounds.midY)) == nil,
                         "Backing pixels must not replace native control hit testing")
            let clip = content.superview!
            precondition(clip.layer?.masksToBounds == true && abs(clip.bounds.height - visible) < 1,
                         "The clip must track the native window throughout shrink and reveal")
            precondition(abs((clip.layer?.cornerRadius ?? 0) - VisualStyle.launcherTopInset / 2 * scale) < 0.01,
                         "Clip radius must match the scaled glass")
            precondition(abs(canvas.width - width) < 1 && abs(canvas.height - height) < 1, "list viewport was resized")
        }
        proposals.insert(canvas.height)
    }
    precondition(fixed ? proposals.count == 1 : proposals.count == 31,
                 "unexpected distinct sizes seen by SwiftUI: \(proposals.count)")
    if fixed {
        host.setCanvasSize(NSSize(width: width - 10, height: height - 10))
        host.layoutSubtreeIfNeeded()
        precondition(abs(content.bounds.height - (height - 10)) < 1, "scale changes must resize canvas")
    }
}
for scale: CGFloat in [0.9, 1, 1.1] {
    compareViewport(fixed: false, scale: scale)
    compareViewport(fixed: true, scale: scale)
}
print("PASS native window reveal: 31 varying heights vs 1 fixed SwiftUI canvas at each of 3 scales")

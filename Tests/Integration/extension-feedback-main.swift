// Synthetic offscreen rendering of the same modifier used by extension pages.
setbuf(stdout, nil)
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
app.finishLaunching()
let data = #"{"title":"Synthetic feedback","message":"fixture message","style":"success","primary":{"id":"one","title":"First action","style":"regular"},"secondary":{"id":"two","title":"Second action","style":"regular"}}"#.data(using: .utf8)!
let toast = try JSONDecoder().decode(MacOSReviewedViewSession.Detail.Toast.self, from: data)
final class FixtureWindow: NSPanel { override var canBecomeKey: Bool { true } }
final class Marker: NSView { override func hitTest(_ point: NSPoint) -> NSView? { nil } }
struct Probe: NSViewRepresentable {
    let id: String
    func makeNSView(context: Context) -> NSView { let v = Marker(); v.identifier = .init(id); return v }
    func updateNSView(_ view: NSView, context: Context) {}
}
let window = FixtureWindow(contentRect: NSRect(x: -20000, y: -20000, width: 600, height: 400), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
window.isReleasedWhenClosed = false
var calls: [String] = []
func expect(_ condition: @autoclosure () -> Bool, _ message: String) { precondition(condition(), message); print("PASS " + message) }
func pump() { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
func show(_ shape: Int, blocked: Bool) {
    let content = Group {
        switch shape {
        case 0: VStack { Text("Synthetic form"); TextField("Value", text: .constant("sample")) }
        case 1: VStack { Text("Synthetic metadata"); ProgressView() }
        default: HStack { Text("Synthetic list"); Text("Synthetic detail") }
        }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Probe(id: "content"))
        .modifier(ExtensionPageFeedback(toast: toast, isBlocked: blocked, send: { calls.append($0) }, testMarker: { AnyView(Probe(id: $0)) }))
        .frame(width: 600, height: 400)
    let host = LauncherHostingView(rootView: content)
    host.sizingOptions = []
    host.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
    window.contentView = host
    window.orderBack(nil)
    pump()
    host.layoutSubtreeIfNeeded()
}
func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
func markers(_ id: String) -> [NSView] { descendants(window.contentView!).filter { $0.identifier?.rawValue == id } }
for shape in 0...2 {
    show(shape, blocked: false)
    expect(markers("feedback").count == 1, "one feedback on shape \(shape)")
    expect(markers("content").count == 1, "underlying content retained on shape \(shape)")
}
for (marker, id) in [("primary", "one"), ("secondary", "two")] {
    let targets = markers(marker)
    expect(targets.count == 1, "one \(marker) action")
    let bounds = targets[0].convert(targets[0].bounds, to: nil)
    let point = NSPoint(x: bounds.midX, y: bounds.midY)
    for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
        let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        window.sendEvent(event)
    }
    pump()
    expect(calls.filter { $0 == id }.count == 1, "\(marker) dispatched once")
}
show(0, blocked: true)
expect(markers("feedback").isEmpty && markers("content").count == 1, "approval or confirmation gate hides feedback and retains content")
expect(calls == ["one", "two"], "blocked feedback dispatches nothing")
window.close()
print("EXTENSION_PAGE_FEEDBACK_PASS")

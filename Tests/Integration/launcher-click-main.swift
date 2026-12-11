import AppKit
import SwiftUI

// Only production UI components and synthetic callbacks. No Model, Delegate,
// services, actual applications, global input posting or user defaults writes.
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
final class FixtureWindow: NSPanel { override var canBecomeKey: Bool { true } }
final class Marker: NSView { override func hitTest(_ point: NSPoint) -> NSView? { nil } }
struct Probe: NSViewRepresentable {
    let id: String
    func makeNSView(context: Context) -> NSView { let view = Marker(); view.identifier = .init(id); return view }
    func updateNSView(_ view: NSView, context: Context) {}
}
final class Counts { var rows = [Int](repeating: 0, count: 5); var footer = 0; var preparations = 0 }
let counts = Counts()
func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
func pump() { RunLoop.current.run(until: Date().addingTimeInterval(0.07)) }
func expect(_ value: @autoclosure () -> Bool, _ message: String) { precondition(value(), message); print("PASS " + message) }
let window = FixtureWindow(contentRect: .init(x: -20_000, y: -20_000, width: 760, height: 470),
    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
window.isReleasedWhenClosed = false
window.isOpaque = false; window.backgroundColor = .clear; window.hasShadow = false
window.isMovableByWindowBackground = true
func click(_ point: NSPoint) {
    for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
        let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        window.sendEvent(event)
    }
    pump()
}
func show(scale: CGFloat, lightweight: Bool) -> LauncherGlassHostView {
    let content = VStack(spacing: 0) {
        TextField("合成搜索", text: .constant("weixin")).textFieldStyle(.plain).padding(15).frame(height: 70)
        ForEach(0..<5) { index in
            ResultListButton(id: index, disabled: index == 3, lightweightClick: lightweight,
                fileDrag: index == 2 ? .init(id: index, select: {}, prepare: { _ in counts.preparations += 1 }) : nil,
                action: { counts.rows[index] += 1 }) {
                ResultListRow(selected: index == 0, layout: .root, showsIcon: index != 0) {
                    Image(systemName: index == 2 ? "doc" : "message.fill")
                } content: {
                    ResultRowText(subtitle: "wechat", placement: index == 1 ? .below : .inline) {
                        Text(index == 0 ? "微信（合成）" : "合成结果 \(index)")
                    } accessories: {
                        ResultRowAccessory(text: index == 2 ? "文件" : "应用", help: "合成附件",
                                           tint: .blue, isTag: index == 1) {
                            Image(systemName: "circle").font(.caption2)
                        }
                    }
                }.background(Probe(id: "row\(index)"))
            }.disabled(index == 4)
        }
        Spacer()
        Button("合成底栏") { counts.footer += 1 }.frame(width: 120, height: 36).background(Probe(id: "footer"))
    }.padding(.horizontal, 10).frame(width: 760, height: 470)
        .background { LauncherBackgroundHitTarget() }
        .scaleEffect(scale).frame(width: 760 * scale, height: 470 * scale)
    let host = LauncherHostingView(rootView: content); host.sizingOptions = []
    let backing = LauncherGlassHostView(content: host, canvasSize: .init(width: 760 * scale, height: 470 * scale), includesGlass: false)
    window.setContentSize(.init(width: 760 * scale, height: 470 * scale))
    window.contentView = backing
    window.setFrameOrigin(.init(x: -20_000, y: -20_000)); window.orderBack(nil)
    pump(); backing.layoutSubtreeIfNeeded()
    expect(host.acceptsFirstMouse(for: nil) && !host.mouseDownCanMoveWindow,
           "launcher host accepts inactive clicks without background dragging at \(scale)")
    return backing
}
for (scale, lightweight): (CGFloat, Bool) in [(1, false), (0.9, true), (1, true), (1.1, true)] {
    let backing = show(scale: scale, lightweight: lightweight)
    for index in 0..<5 {
        let marker = descendants(backing).first { $0.identifier?.rawValue == "row\(index)" }!
        let rect = marker.convert(marker.bounds, to: nil)
        expect(abs(rect.width - 740 * scale) < 0.5, "row \(index) fills the result viewport at \(scale)")
        for x: CGFloat in [3, 25, 85, 180, 300, 500, 736] {
            let point = NSPoint(x: rect.minX + x * scale, y: rect.midY)
            let hit = backing.hitTest(backing.convert(point, from: nil))
            if index < 3 && (!lightweight || index == 2) {
                expect(hit is ResultFileDragView && hit?.acceptsFirstMouse(for: nil) == true && hit?.mouseDownCanMoveWindow == false,
                       "row \(index) native receiver includes x=\(x) at \(scale)")
            } else { expect(hit != nil && !(hit is ResultFileDragView), "command and disabled rows use no native drag receiver") }
            let before = counts.rows
            click(point)
            let expected = before.enumerated().map { $0.element + ($0.offset == index && index < 3 ? 1 : 0) }
            expect(counts.rows == expected, "row \(index) dispatches only its enabled action once at x=\(x), scale=\(scale)")
        }
    }
    expect(counts.preparations == 0, "ordinary clicks never acquire file drag access")
    let before = counts.rows, beforeFooter = counts.footer
    let blank = NSPoint(x: 430 * scale, y: 100 * scale)
    let hit = backing.hitTest(backing.convert(blank, from: nil))
    expect(hit != nil && hit?.acceptsFirstMouse(for: nil) == true && hit?.mouseDownCanMoveWindow == false,
           "blank launcher content has an inert first-click receiver")
    click(blank)
    expect(window.isVisible && counts.rows == before && counts.footer == beforeFooter,
           "blank click keeps the window visible without executing a result")
    let footer = descendants(backing).first { $0.identifier?.rawValue == "footer" }!
    let rect = footer.convert(footer.bounds, to: nil), oldFooter = counts.footer
    click(.init(x: rect.midX, y: rect.midY))
    expect(counts.footer == oldFooter + 1, "foreground controls remain clickable above the background target")
    expect(backing.hitTest(.init(x: -10, y: -10)) == nil, "native host does not claim points outside its window")
}
// Retrieve only our synthetic events from this process's queue. This supplies
// AppKit's current-event context to the production native hit-test implementation.
let backing = window.contentView!
let marker = descendants(backing).first { $0.identifier?.rawValue == "row0" }!
let row = marker.convert(marker.bounds, to: nil)
let point = NSPoint(x: row.midX, y: row.midY)
let right = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
    windowNumber: window.windowNumber, context: nil, eventNumber: 77, clickCount: 1, pressure: 1)!
app.postEvent(right, atStart: true)
expect(app.nextEvent(matching: .rightMouseDown, until: Date().addingTimeInterval(0.2), inMode: .default, dequeue: true) != nil,
       "fixture dequeues its own local right-click event")
expect(!(backing.hitTest(backing.convert(point, from: nil)) is ResultFileDragView),
       "right-click passes through the row receiver to the existing context-menu responder")
let scroll = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 120, wheel2: 0, wheel3: 0)!
app.postEvent(NSEvent(cgEvent: scroll)!, atStart: true)
expect(app.nextEvent(matching: .scrollWheel, until: Date().addingTimeInterval(0.2), inMode: .default, dequeue: true) != nil,
       "fixture dequeues its own local scroll event")
let fileMarker = descendants(backing).first { $0.identifier?.rawValue == "row2" }!
let fileRect = fileMarker.convert(fileMarker.bounds, to: nil)
expect(backing.hitTest(backing.convert(.init(x: fileRect.midX, y: fileRect.midY), from: nil)) is ResultFileDragView,
       "file row keeps its native receiver for scrolling")
let commandHit = backing.hitTest(backing.convert(point, from: nil))
expect(commandHit != nil && !(commandHit is ResultFileDragView),
       "command row stays inside the launcher hit region without a native drag receiver")
window.close()
print("LAUNCHER_CLICK_UI_PASS: no user app opened, no global input or foreground activation")

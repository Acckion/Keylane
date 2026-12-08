import AppKit
import SwiftUI
import Combine

// Exercise actual routing/hosting/row types in an inactive offscreen window.
// A receiving scroll-view probe records delivery; this does not claim physical
// WindowServer dispatch or a real device's scrolling/IME acceptance.
setbuf(stdout, nil)
MainActor.assumeIsolated {
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
final class Wheel: NSEvent {
    let owner: NSWindow?
    let point: NSPoint
    let vertical: CGFloat
    let horizontal: CGFloat
    let touchPhase: NSEvent.Phase
    let inertia: NSEvent.Phase
    init(owner: NSWindow?, point: NSPoint, vertical: CGFloat = -40, horizontal: CGFloat = 0,
         phase: NSEvent.Phase = [], momentum: NSEvent.Phase = []) {
        self.owner = owner; self.point = point; self.vertical = vertical; self.horizontal = horizontal
        touchPhase = phase; inertia = momentum; super.init()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var type: NSEvent.EventType { .scrollWheel }
    override var window: NSWindow? { owner }
    override var windowNumber: Int { owner?.windowNumber ?? 0 }
    override var locationInWindow: NSPoint { point }
    override var scrollingDeltaY: CGFloat { vertical }
    override var scrollingDeltaX: CGFloat { horizontal }
    override var phase: NSEvent.Phase { touchPhase }
    override var momentumPhase: NSEvent.Phase { inertia }
}
final class ScrollProbe: NSScrollView {
    var received: [NSEvent] = []
    var relay: ((NSEvent) -> Void)?
    override func scrollWheel(with event: NSEvent) { received.append(event); relay?(event) }
}
final class Document: NSView { override var isFlipped: Bool { true } }
final class Window: NSPanel { override var canBecomeKey: Bool { true } }
struct Native: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ view: NSView, context: Context) {}
}
@MainActor func expect(_ value: @autoclosure @MainActor () -> Bool, _ message: String) { precondition(value(), message); print("PASS " + message) }
func pump(_ time: TimeInterval = 0.12) { RunLoop.current.run(until: Date().addingTimeInterval(time)) }
let loading = CurrentValueSubject<Bool, Never>(false)
let background = Window(contentRect: .init(x: -20_000, y: -20_000, width: 760, height: 470),
    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
let window = Window(contentRect: background.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
background.isReleasedWhenClosed = false; window.isReleasedWhenClosed = false
let behind = ScrollProbe(frame: .init(x: 0, y: 0, width: 760, height: 470)); background.contentView = behind
background.orderBack(nil)
var clickCount = 0
for scale: CGFloat in [0.9, 1, 1.1] {
    let container = NSView(frame: .init(x: 0, y: 0, width: 760, height: 470))
    let left = ScrollProbe(frame: .init(x: 0, y: 0, width: 350, height: 470))
    let right = ScrollProbe(frame: .init(x: 390, y: 0, width: 350, height: 470))
    for scroll in [left, right] {
        let document = Document(frame: .init(x: 0, y: 0, width: 350, height: 2400))
        scroll.documentView = document; scroll.hasVerticalScroller = true
        container.addSubview(scroll)
    }
    let row = ResultFileDragView(frame: .init(x: 0, y: 60, width: 300, height: 40))
    row.click = { clickCount += 1 }; left.documentView!.addSubview(row)
    let root = Native(view: container).frame(width: 760, height: 470)
        .overlay(alignment: .top) { WindowLoadingIndicator(loading: loading.eraseToAnyPublisher()) }
        .background { LauncherBackgroundHitTarget() }
        .scaleEffect(scale).frame(width: 760 * scale, height: 470 * scale)
    let host = LauncherHostingView(rootView: root); host.sizingOptions = []
    let backing = LauncherGlassHostView(content: host, canvasSize: .init(width: 760 * scale, height: 470 * scale), includesGlass: false)
    window.setContentSize(.init(width: 760 * scale, height: 470 * scale)); window.contentView = backing
    window.setFrameOrigin(.init(x: -20_000, y: -20_000)); window.orderBack(nil); pump()
    func event(over view: NSView, vertical: CGFloat = -40, phase: NSEvent.Phase = [], momentum: NSEvent.Phase = []) -> Wheel {
        Wheel(owner: window, point: view.convert(.init(x: view.bounds.midX, y: view.bounds.midY), to: nil),
              vertical: vertical, phase: phase, momentum: momentum)
    }
    for active in [false, true, false] {
        loading.send(active); pump(0.3) // Pass the indicator's 200 ms appearance delay.
        let before = left.received.count
        let down = event(over: row, phase: .began)
        row.scrollWheel(with: down)
        expect(left.received.count == before + 1 && left.received.last === down,
               "row delivers the original wheel to its enclosing scroll view, loading=\(active), scale=\(scale)")
        let up = event(over: row, vertical: 40, momentum: .changed)
        row.scrollWheel(with: up)
        expect(left.received.last === up && left.received.last?.momentumPhase == .changed,
               "upward momentum retains its event and phase")
        let emptyChrome = event(over: right)
        let other = right.received.count
        host.scrollWheel(with: emptyChrome)
        expect(right.received.count == other + 1 && right.received.last === emptyChrome,
               "host fallback selects the scroll view under the pointer")
        let backingCount = right.received.count
        backing.scrollWheel(with: emptyChrome)
        expect(right.received.count == backingCount + 1, "native clipping/backdrop host also delivers to the pointer's scroller")
        expect(behind.received.isEmpty && clickCount == 0, "loading/scrolling never reaches the other window or activates rows")
    }
    left.relay = { backing.scrollWheel(with: $0) }
    let edge = event(over: row), count = left.received.count
    row.scrollWheel(with: edge)
    expect(left.received.count == count + 1, "an unhandled/boundary event cannot recursively redispatch to the same scroller")
    row.scrollWheel(with: edge)
    expect(left.received.count == count + 2, "reentrancy protection releases after each delivery")
    left.relay = nil
    let before = left.received.count + right.received.count
    left.isHidden = true; right.isHidden = true
    host.scrollWheel(with: event(over: host))
    expect(left.received.count + right.received.count == before && behind.received.isEmpty,
           "empty/loading content consumes a local wheel without dispatching elsewhere")
    left.isHidden = false; right.isHidden = false
    let foreign = Wheel(owner: background, point: event(over: row).point)
    expect(!LauncherScrollRouting.route(foreign, from: host), "an event owned by another window is not captured")
    let outside = Wheel(owner: window, point: .init(x: -20, y: -20))
    expect(!LauncherScrollRouting.route(outside, from: host), "pointer outside launcher bounds retains normal routing")
    let local = event(over: right)
    let unbound = Wheel(owner: nil, point: window.convertPoint(toScreen: local.point))
    expect(LauncherScrollRouting.route(unbound, from: host) && right.received.last === unbound,
           "unbound event screen coordinates are converted into this window")
    window.orderOut(nil)
    expect(!LauncherScrollRouting.route(local, from: host), "hidden launcher cannot retain wheel ownership")
}
window.close(); background.close()
print("LAUNCHER_SCROLL_ROUTING_PASS: probe deliveries, not physical device or WindowServer acceptance")

}

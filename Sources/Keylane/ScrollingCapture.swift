import AppKit
import ScreenCaptureKit
import SwiftUI
import KeylaneCore

/// Screen capture never uses a Keylane window filter: all of our windows are excluded.
final class ScrollingCapture: ObservableObject {
    static let shared = ScrollingCapture()
    @Published var status = "准备截图"
    @Published var automatic = false
    @Published var paused = false
    @Published var busy = false
    @Published private(set) var frameCount = 0
    private var overlays: [NSPanel] = []
    private var controls: NSPanel?
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var stitcher = ScrollingScreenshot()
    private var target: NSRunningApplication?
    private var source: (SCContentFilter, SCStreamConfiguration)?
    private var region = CGRect.zero
    private var scale: CGFloat = 1
    private var stillFrames = 0
    private var permission: PermissionFeature?

    func begin(permission: PermissionFeature) {
        guard permission.available, controls == nil, overlays.isEmpty else { return }
        self.permission = permission
        target = (NSApp.delegate as? Delegate)?.previousApplication ?? NSWorkspace.shared.frontmostApplication
        guard target?.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        (NSApp.delegate as? Delegate)?.hideLauncher()
        (NSApp.delegate as? Delegate)?.settingsWindow?.orderOut(nil)
        generation = UUID(); stitcher = ScrollingScreenshot(); source = nil; stillFrames = 0
        automatic = false; paused = false; busy = false; frameCount = 0
        for screen in NSScreen.screens {
            let panel = CaptureSelectionPanel(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            panel.level = .screenSaver; panel.isOpaque = false; panel.backgroundColor = .clear
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]; panel.isReleasedWhenClosed = false
            let view = CaptureRegionView(frame: CGRect(origin: .zero, size: screen.frame.size))
            view.selected = { [weak self] rect in self?.select(rect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY), screen: screen) }
            view.cancel = { [weak self] in self?.cancel() }
            panel.contentView = view; overlays.append(panel); panel.makeKeyAndOrderFront(nil); panel.makeFirstResponder(view)
        }
    }

    private func select(_ rect: CGRect, screen: NSScreen) {
        guard rect.width >= 100, rect.height >= 100 else { status = "请至少选择 100 × 100 的区域"; return }
        overlays.forEach { $0.close() }; overlays = []
        let token = generation
        scale = screen.backingScaleFactor
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        let local = CGRect(x: rect.minX - screen.frame.minX, y: screen.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
        let displayBounds = displayID.map { CGDisplayBounds($0) } ?? .zero
        region = local.offsetBy(dx: displayBounds.minX, dy: displayBounds.minY)
        let panel = NSPanel(contentRect: CGRect(x: screen.visibleFrame.midX - 260, y: screen.visibleFrame.minY + 24, width: 520, height: 100),
                            styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "截长图 · 屏幕正文区域"; panel.level = .floating; panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: ScrollingCaptureControls(capture: self))
        controls = panel; panel.orderFrontRegardless()
        target?.activate()
        task = Task { @MainActor in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                guard generation == token, let display = content.displays.first(where: { $0.displayID == displayID }) else { return }
                let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
                guard !own.isEmpty else { throw CocoaError(.featureUnsupported) }
                let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
                let configuration = SCStreamConfiguration()
                configuration.sourceRect = local; configuration.width = Int(rect.width * scale); configuration.height = Int(rect.height * scale)
                configuration.showsCursor = false
                source = (filter, configuration)
                while !Task.isCancelled, generation == token {
                    if !paused { await sample(token: token) }
                    try await Task.sleep(for: .milliseconds(automatic ? 650 : 300))
                }
            } catch is CancellationError {} catch {
                if generation == token { status = "屏幕捕获失败：\(error.localizedDescription)"; paused = true }
            }
        }
    }

    private func sample(token: UUID) async {
        guard !busy, let source else { return }
        guard permission?.available == true else { paused = true; automatic = false; status = "屏幕录制权限或截图功能已关闭"; return }
        guard target?.isTerminated == false, NSWorkspace.shared.frontmostApplication?.processIdentifier == target?.processIdentifier else {
            paused = true; status = "目标应用已改变，请切回原应用后继续"; return
        }
        busy = true
        defer { if token == generation { busy = false } }
        do {
            let image = try await SCScreenshotManager.captureImage(contentFilter: source.0, configuration: source.1)
            guard token == generation, !Task.isCancelled, !paused, permission?.available == true else { return }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target?.processIdentifier else {
                paused = true; status = "目标应用已改变，已暂停捕获"; return
            }
            let current = stitcher
            let (next, update) = await Task.detached(priority: .userInitiated) {
                var next = current; let result = next.append(image); return (next, result)
            }.value
            guard token == generation, !Task.isCancelled, !paused, permission?.available == true else { return }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target?.processIdentifier else {
                paused = true; status = "目标应用已改变，已暂停捕获"; return
            }
            stitcher = next; frameCount = next.count
            switch update {
            case .first, .appended:
                stillFrames = 0; status = "已捕获 \(next.count) 屏 · \(next.height) 像素高"
            case .unchanged:
                stillFrames += 1
                if automatic && stillFrames >= 5 { automatic = false; paused = true; status = "画面不再移动，已暂停；可完成或继续" }
            case .unmatched:
                automatic = false; paused = true; status = "未找到可靠重叠，请向上回滚一些再继续"
            case .limit:
                automatic = false; paused = true; status = "已达到长度或像素上限，请完成保存"
            }
            if automatic && !paused {
                guard AXIsProcessTrusted() else { automatic = false; status = "自动滚动需要辅助功能权限，可继续手动滚动"; return }
                let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                    wheel1: -Int32(region.height * 0.25), wheel2: 0, wheel3: 0)
                event?.location = CGPoint(x: region.midX, y: region.midY)
                event?.post(tap: .cghidEventTap)
            }
        } catch { if token == generation { paused = true; status = "捕获失败：\(error.localizedDescription)" } }
    }

    func toggleAutomatic() {
        if !automatic && !AXIsProcessTrusted() {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            status = "请授权辅助功能后重试自动滚动；手动模式无需此权限"
            return
        }
        automatic.toggle(); paused = false; stillFrames = 0; target?.activate()
    }
    func resume() { paused.toggle(); stillFrames = 0; if !paused { target?.activate() } }
    func finish() {
        guard !busy, stitcher.count > 0 else { return }
        task?.cancel(); paused = true
        let token = generation, value = stitcher, scale = scale
        busy = true
        Task { @MainActor in
            let image = await Task.detached(priority: .userInitiated) { value.image() }.value
            guard token == generation else { return }
            busy = false
            guard let image else { status = "无法生成长图，可重试或取消"; return }
            do {
                try KeylaneToolActions.deliverCapture(image, scale: scale, label: "长截图")
                cancel()
            } catch { status = "保存失败：\(error.localizedDescription)" }
        }
    }
    func cancel() {
        generation = UUID(); task?.cancel(); task = nil
        overlays.forEach { $0.close() }; overlays = []; controls?.close(); controls = nil
        source = nil; stitcher = ScrollingScreenshot(); busy = false; frameCount = 0
    }
}

private struct ScrollingCaptureControls: View {
    @ObservedObject var capture: ScrollingCapture
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(capture.status).font(.caption).lineLimit(2)
            HStack {
                Text("手动滚动会自动拼接").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(capture.automatic ? "改为手动" : "自动滚动") { capture.toggleAutomatic() }
                Button(capture.paused ? "继续" : "暂停") { capture.resume() }
                Button("完成") { capture.finish() }.disabled(capture.busy || capture.frameCount == 0)
                Button("取消") { capture.cancel() }
            }
        }.padding(12).frame(width: 520)
    }
}
private final class CaptureSelectionPanel: NSPanel { override var canBecomeKey: Bool { true } }
private final class CaptureRegionView: NSView {
    var selected: ((CGRect) -> Void)?
    var cancel: (() -> Void)?
    private var start: CGPoint?
    private var selection = CGRect.zero
    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with event: NSEvent) { start = convert(event.locationInWindow, from: nil) }
    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }; let end = convert(event.locationInWindow, from: nil)
        selection = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y)).intersection(bounds)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) { mouseDragged(with: event); if selection.width >= 100 && selection.height >= 100 { selected?(selection) } }
    override func keyDown(with event: NSEvent) { if event.keyCode == 53 { cancel?() } }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.25).setFill(); bounds.fill()
        NSColor.white.setStroke(); NSBezierPath(rect: selection).stroke()
        ("拖选可滚动正文（避开固定栏）；Esc 取消" as NSString).draw(at: CGPoint(x: 30, y: bounds.height - 60),
            withAttributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 20)])
    }
}

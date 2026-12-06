import AppKit
import ScreenCaptureKit
import SwiftUI
import KeylaneCore

/// Screen capture never uses a Keylane window filter: all of our windows are excluded.
final class ScrollingCapture: ObservableObject {
    static let shared = ScrollingCapture()
    @Published var status = "准备截图"
    @Published var automatic = false
    @Published private var session = ScrollingCaptureSession()
    var paused: Bool { session.phase != .capturing }
    @Published var busy = false
    @Published private(set) var frameCount = 0
    private var overlays: [NSPanel] = []
    private var controls: ScrollingCapturePanel?
    private var task: Task<Void, Never>?
    private var foregroundObserver: NSObjectProtocol?
    private var stitcher = ScrollingScreenshot()
    private var target: NSRunningApplication?
    private var source: (SCContentFilter, SCStreamConfiguration)?
    private var region = CGRect.zero
    private var scale: CGFloat = 1
    private var stillFrames = 0
    private var permission: PermissionFeature?

    func begin(permission: PermissionFeature) {
        guard permission.available, controls == nil, overlays.isEmpty else { return }
        let current = NSWorkspace.shared.frontmostApplication
        let cached = (NSApp.delegate as? Delegate)?.previousApplication
        guard let pid = ScrollingCaptureSession.target(current: current?.processIdentifier,
                                                       cached: cached?.processIdentifier,
                                                       own: ProcessInfo.processInfo.processIdentifier),
              let application = NSRunningApplication(processIdentifier: pid), !application.isTerminated else { return }
        self.permission = permission
        target = application
        session.begin(target: pid)
        (NSApp.delegate as? Delegate)?.hideLauncher()
        (NSApp.delegate as? Delegate)?.settingsWindow?.orderOut(nil)
        stitcher = ScrollingScreenshot(); source = nil; stillFrames = 0
        automatic = false; busy = false; frameCount = 0
        guard !NSScreen.screens.isEmpty else { cancel(); return }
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
        guard session.phase == .selecting else { return }
        guard rect.width >= 100, rect.height >= 100 else { status = "请至少选择 100 × 100 的区域"; return }
        overlays.forEach { $0.close() }; overlays = []
        let token = session.generation
        scale = screen.backingScaleFactor
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        let local = CGRect(x: rect.minX - screen.frame.minX, y: screen.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
        let displayBounds = displayID.map { CGDisplayBounds($0) } ?? .zero
        region = local.offsetBy(dx: displayBounds.minX, dy: displayBounds.minY)
        let panel = ScrollingCapturePanel(rect: CGRect(x: screen.visibleFrame.midX - 260, y: screen.visibleFrame.minY + 24, width: 520, height: 100))
        panel.onClose = { [weak self] in self?.cancel() }
        panel.contentView = NSHostingView(rootView: ScrollingCaptureControls(capture: self))
        controls = panel; panel.orderFrontRegardless()
        target?.activate()
        task = Task { @MainActor in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                guard session.isCurrent(token), !Task.isCancelled else { return }
                guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw CocoaError(.featureUnsupported) }
                let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
                guard !own.isEmpty else { throw CocoaError(.featureUnsupported) }
                let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
                let configuration = SCStreamConfiguration()
                configuration.sourceRect = local; configuration.width = Int(rect.width * scale); configuration.height = Int(rect.height * scale)
                configuration.showsCursor = false
                source = (filter, configuration)
                session.ready()
                foregroundObserver = NSWorkspace.shared.notificationCenter.addObserver(
                    forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
                ) { [weak self] notification in
                    guard let self, self.session.isCurrent(token),
                          let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                          application.processIdentifier != self.session.targetPID else { return }
                    self.session.pause(); self.automatic = false
                    self.status = "目标应用已改变，请切回原应用后继续"
                }
                while !Task.isCancelled, session.isCurrent(token) {
                    if !paused { await sample(token: token) }
                    try await Task.sleep(for: .milliseconds(automatic ? 650 : 300))
                }
            } catch is CancellationError {} catch {
                if session.isCurrent(token) {
                    cancel()
                    (NSApp.delegate as? Delegate)?.toast.show("屏幕捕获失败：\(error.localizedDescription)", style: .failure)
                }
            }
        }
    }

    private func sample(token: UUID) async {
        guard !busy, let source, session.isCurrent(token), !Task.isCancelled else { return }
        guard permission?.available == true else { session.pause(); automatic = false; status = "屏幕录制权限或截图功能已关闭"; return }
        guard permitsSample(token) else {
            session.pause(); status = "目标应用已改变，请切回原应用后继续"; return
        }
        let sampleGeneration = session.sampleGeneration
        busy = true
        defer { if session.isCurrent(token) { busy = false } }
        do {
            let image = try await SCScreenshotManager.captureImage(contentFilter: source.0, configuration: source.1)
            guard session.isCurrent(token), session.sampleGeneration == sampleGeneration,
                  !Task.isCancelled, !paused, permission?.available == true else { return }
            guard permitsSample(token) else {
                session.pause(); status = "目标应用已改变，已暂停捕获"; return
            }
            let current = stitcher
            let (next, update) = await Task.detached(priority: .userInitiated) {
                var next = current; let result = next.append(image); return (next, result)
            }.value
            guard session.isCurrent(token), session.sampleGeneration == sampleGeneration,
                  !Task.isCancelled, !paused, permission?.available == true else { return }
            guard permitsSample(token) else {
                session.pause(); status = "目标应用已改变，已暂停捕获"; return
            }
            stitcher = next; frameCount = next.count
            switch update {
            case .first, .appended:
                stillFrames = 0; status = "已捕获 \(next.count) 屏 · \(next.height) 像素高"
            case .unchanged:
                stillFrames += 1
                if automatic && stillFrames >= 5 { automatic = false; session.pause(); status = "画面不再移动，已暂停；可完成或继续" }
            case .unmatched:
                automatic = false; session.pause(); status = "未找到可靠重叠，请向上回滚一些再继续"
            case .limit:
                automatic = false; session.pause(); status = "已达到长度或像素上限，请完成保存"
            }
            if automatic && !paused {
                guard AXIsProcessTrusted() else { automatic = false; status = "自动滚动需要辅助功能权限，可继续手动滚动"; return }
                let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                    wheel1: -Int32(region.height * 0.25), wheel2: 0, wheel3: 0)
                event?.location = CGPoint(x: region.midX, y: region.midY)
                guard permitsSample(token), !Task.isCancelled else { session.pause(); return }
                if let pid = session.targetPID { event?.postToPid(pid) }
            }
        } catch { if session.isCurrent(token) { session.pause(); status = "捕获失败：\(error.localizedDescription)" } }
    }

    private func permitsSample(_ token: UUID) -> Bool {
        session.permitsSample(token, foreground: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                              targetAlive: target?.isTerminated == false, permission: permission?.available == true)
    }

    func toggleAutomatic() {
        guard session.phase == .capturing || session.phase == .paused else { return }
        if !automatic && !AXIsProcessTrusted() {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            status = "请授权辅助功能后重试自动滚动；手动模式无需此权限"
            return
        }
        automatic.toggle(); session.resume(); stillFrames = 0; target?.activate()
    }
    func resume() {
        guard session.phase == .capturing || session.phase == .paused else { return }
        if paused { session.resume(); target?.activate() } else { session.pause() }
        stillFrames = 0
    }
    func finish() {
        guard !busy, stitcher.count > 0 else { return }
        guard session.beginExport() else { return }
        automatic = false
        let token = session.generation, value = stitcher, scale = scale
        busy = true
        Task { @MainActor in
            let image = await Task.detached(priority: .userInitiated) { value.image() }.value
            guard session.isCurrent(token) else { return }
            busy = false
            guard let image else { session.exportFailed(); status = "无法生成长图，可继续捕获、重试或取消"; return }
            do {
                try KeylaneToolActions.deliverCapture(image, scale: scale, label: "长截图")
                cancel()
            } catch { session.exportFailed(); status = "保存失败：\(error.localizedDescription)" }
        }
    }
    func cancel() {
        session.end(); task?.cancel(); task = nil
        if let foregroundObserver { NSWorkspace.shared.notificationCenter.removeObserver(foregroundObserver) }
        foregroundObserver = nil
        overlays.forEach { $0.close() }; overlays = []
        let panel = controls; controls = nil; panel?.onClose = nil; panel?.delegate = nil; panel?.close()
        source = nil; target = nil; permission = nil; stitcher = ScrollingScreenshot()
        automatic = false; busy = false; frameCount = 0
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
                Button(capture.automatic ? "改为手动" : "自动滚动") { capture.toggleAutomatic() }.disabled(capture.busy)
                Button(capture.paused ? "继续" : "暂停") { capture.resume() }.disabled(capture.busy && capture.paused)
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

import AppKit
import Foundation
import KeylaneCore
import ServiceManagement

/// One consent rendezvous, owned by one reviewed Launcher command visit.
@MainActor
final class MacOSLauncherSafariConsent {
    static let plist = "org.keylane.launcher.safari.plist"
    enum Outcome {
        case paired(MacOSReviewedBrowserSession)
        case cancelled, unavailable, expired
    }

    private static var identity: MacOSReviewedSafariNativeEndpoint.Identity? {
        guard Bundle.main.object(forInfoDictionaryKey: "KeylaneSafariPreview") as? Bool == true else { return nil }
        return MacOSReviewedSafariNativeEndpoint.Identity.current(identifier: "org.keylane.launcher")
    }

    static var isAvailable: Bool { identity != nil }

    private let control: MacOSReviewedSafariControl
    private var sheet: (id: UUID, window: NSWindow)?

    init?() {
        guard let identity = Self.identity else { return nil }
        control = MacOSReviewedSafariControl { payload in
            await MacOSReviewedSafariNativeEndpoint.sendHost(payload: payload, identity: identity)
        }
    }

    /// Call after the user explicitly accepts the native registration prompt.
    private func start() async -> Bool {
        guard active else { return false }
        let service = SMAppService.agent(plistName: Self.plist)
        if service.status == .notRegistered { try? service.register() }
        guard service.status == .enabled else { return false }
        return await control.arm()
    }

    private func waitForApproval() async -> MacOSReviewedBrowserSession? {
        let deadline = ContinuousClock.now + .seconds(40)
        while active, !Task.isCancelled, ContinuousClock.now < deadline {
            if let session = await control.claim() { return session }
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return nil }
        }
        return nil
    }

    func pair(in window: NSWindow, current: @escaping @MainActor () -> Bool) async -> Outcome {
        guard current() else { return .cancelled }
        let intro = NSAlert()
        intro.messageText = "连接 Safari 当前标签页？"
        intro.informativeText = "Keylane 会启动本机连接服务。你还需要在 Safari 扩展中批准当前标签页。只读取你批准页面的纯文本。"
        intro.addButton(withTitle: "连接")
        intro.addButton(withTitle: "取消")
        guard await present(intro, in: window), current() else { return .cancelled }
        guard await start() else { retire(); return .unavailable }
        guard current() else { retire(); return .cancelled }
        let waiting = NSAlert()
        waiting.messageText = "请在 Safari 中批准当前标签页"
        waiting.informativeText = "点按 Safari 工具栏中的 Keylane 扩展，选择「允许读取当前标签页」。"
        waiting.addButton(withTitle: "取消")
        let presenter = Task { @MainActor in
            _ = await present(waiting, in: window)
            if !Task.isCancelled { retire() }
        }
        defer { presenter.cancel() }
        guard let session = await waitForApproval(), current(), active else {
            let expired = current() && active
            retire()
            return expired ? .expired : .cancelled
        }
        return .paired(session)
    }

    func readPreview(from session: MacOSReviewedBrowserSession) async -> String? {
        await control.readPreview(from: session)
    }

    private func present(_ alert: NSAlert, in window: NSWindow) async -> Bool {
        guard sheet == nil, window.attachedSheet == nil, window.isVisible, !Task.isCancelled else { return false }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: false); return }
                sheet = (id, alert.window)
                alert.beginSheetModal(for: window) { [weak self] result in
                    let current = self?.sheet?.id == id
                    if current { self?.sheet = nil }
                    continuation.resume(returning: current && result == .alertFirstButtonReturn)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.dismiss(id: id) }
        }
    }

    private func dismiss(id: UUID? = nil) {
        guard let sheet, id == nil || id == sheet.id else { return }
        self.sheet = nil
        sheet.window.sheetParent?.endSheet(sheet.window, returnCode: .cancel)
    }

    func retire() { control.retire(); dismiss() }
    var active: Bool { control.active }
}

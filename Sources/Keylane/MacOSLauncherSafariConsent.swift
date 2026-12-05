import AppKit
import Foundation
import KeylaneCore
import ServiceManagement

/// One consent rendezvous, owned by one reviewed Launcher command visit.
@MainActor
final class MacOSLauncherSafariConsent {
    static let plist = "org.keylane.launcher.safari.plist"

    private let control: MacOSReviewedSafariControl

    init?() {
        guard Bundle.main.object(forInfoDictionaryKey: "KeylaneSafariPreview") as? Bool == true,
              let identity = MacOSReviewedSafariNativeEndpoint.Identity.current(identifier: "org.keylane.launcher") else { return nil }
        control = MacOSReviewedSafariControl { payload in
            await MacOSReviewedSafariNativeEndpoint.sendHost(payload: payload, identity: identity)
        }
    }

    /// Call after the user explicitly accepts the native registration prompt.
    func start() async -> Bool {
        guard active else { return false }
        let service = SMAppService.agent(plistName: Self.plist)
        if service.status == .notRegistered { try? service.register() }
        guard service.status == .enabled else { return false }
        return await control.arm()
    }

    func waitForApproval() async -> MacOSReviewedBrowserSession? {
        let deadline = ContinuousClock.now + .seconds(40)
        while active, !Task.isCancelled, ContinuousClock.now < deadline {
            if let session = await control.claim() { return session }
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return nil }
        }
        return nil
    }

    func retire() { control.retire() }
    var active: Bool { control.active }
}

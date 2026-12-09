import Foundation

@main
struct SafariRelayMain {
    static func main() {
        guard let identity = MacOSReviewedSafariNativeEndpoint.Identity.current(identifier: "org.keylane.launcher.safarirelay") else { return }
        let endpoint = MacOSReviewedSafariNativeEndpoint(relay: MacOSReviewedSafariRelay(), identity: identity)
        let browser = NSXPCListener(machServiceName: identity.service)
        let control = NSXPCListener(machServiceName: identity.controlService)
        endpoint.configure(browser)
        endpoint.configure(control, control: true)
        browser.resume()
        control.resume()
        withExtendedLifetime((endpoint, browser, control)) { dispatchMain() }
    }
}

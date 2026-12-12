import Foundation

/// App-owned, exact-source opt-in. Never decoded from extension metadata.
package struct MacOSRendererInstallPolicy: Sendable {
    private let approvedSource: RaycastStoreSource?
    package static let legacy = Self(approvedSource: nil)
    private init(approvedSource: RaycastStoreSource?) { self.approvedSource = approvedSource }

    package static func react1931(for source: RaycastStoreSource) throws -> Self {
        #if KEYLANE_LOCAL_STORE_TEST
        // The local view contract is validated from the bound manifest during staging.
        if source == MacOSLocalTrialSource.vscode { return Self(approvedSource: source) }
        #endif
        guard let entry = MacOSReviewedRaycastCommand.entry(for: source),
              (entry.mode == .view || entry.mode == .menuBar), MacOSReviewedViewSession.canRun(entry.capabilities) else {
            throw RaycastStoreArtifactSeal.Failure.recipe
        }
        return Self(approvedSource: source)
    }
    package func profile(for source: RaycastStoreSource) -> MacOSReviewedRaycastViewAdapter.RendererProfile {
        source == approvedSource ? .react1931 : .legacy
    }
    package func identity(for source: RaycastStoreSource) -> RendererReceiptIdentity? {
        profile(for: source) == .react1931 ? .react1931 : nil
    }
}

/// Internal host service contract; never implemented by extension code.
protocol MacOSRendererInstallPolicyProviding {
    var rendererInstallPolicy: MacOSRendererInstallPolicy { get }
}

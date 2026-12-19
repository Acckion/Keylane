import Foundation

/// Value state used by the Store controller. Keeping these transitions together
/// prevents one extension's operation from invalidating unrelated command rows.
public struct RaycastStorePresentationState: Sendable {
    public var launchReady: Set<String> = []
    public var installationMessages: [String: String] = [:]
    public var needsReconciliation: Set<String> = []
    public var readinessMessages: [String: String] = [:]
    public init() {}

    public mutating func invalidateReadiness(installationID: UUID?, slug: String) {
        if let installationID {
            let prefix = installationID.uuidString + "/"
            launchReady = launchReady.filter { !$0.hasPrefix(prefix) }
        }
        readinessMessages.removeValue(forKey: slug)
    }

    /// Call only after an authoritative inventory read succeeds. Errors must leave
    /// reconciliation feedback intact so a failed read is never presented as repair.
    public mutating func inventoryRestored() {
        launchReady.removeAll()
        installationMessages.removeAll()
        needsReconciliation.removeAll()
        readinessMessages.removeAll()
    }

    // A filtered-out row cannot trigger the lazy catalog detail request.
    package static func matchesSearch(_ query: String, slug: String, title: String,
                                      details: RaycastPublicCatalog.Details?, installed: RaycastExtensionManifest?) -> Bool {
        let fields = [slug, title, details?.description, details?.author, installed?.description, installed?.author]
        return fields.contains { $0?.localizedStandardContains(query) == true }
            || details?.keywords?.contains { $0.localizedStandardContains(query) } == true
    }

    package enum CatalogAdmission: Equatable {
        case unsupportedPlatform
        case browseOnly
        case reviewed(commands: Int, tools: Int)
        case testAttempt

        package var permitsAttempt: Bool {
            switch self {
            case .reviewed, .testAttempt: return true
            case .unsupportedPlatform, .browseOnly: return false
            }
        }
    }

    /// A catalog listing does not establish capability support or successful
    /// installation. Local attempts keep all installer and runtime checks.
    package static func catalogAdmission(source: RaycastStoreSource, supportsMacOS: Bool?,
                                         catalog: RaycastPublicCatalog.Index? = nil) -> CatalogAdmission {
        if supportsMacOS == false { return .unsupportedPlatform }
        guard source.slug != MacOSReviewedDeveloperExamples.slug else { return .browseOnly }
        let modules = MacOSReviewedRaycastCommand.commands(for: source).filter {
            switch $0.mode {
            case .noView: return $0.capabilities.isSubset(of: MacOSNoViewCapabilities.supported)
            case .view, .menuBar: return MacOSReviewedViewSession.canRun($0.capabilities)
            }
        }
        let toolCount = MacOSReviewedStoreTool.production.first { $0.source == source }?.entries.count ?? 0
        if !modules.isEmpty || toolCount > 0 { return .reviewed(commands: modules.count, tools: toolCount) }
        #if KEYLANE_LOCAL_STORE_TEST
        if let catalog, catalog.slugs.contains(source.slug),
           (source.slug == MacOSLocalTrialSource.vscode.slug
                ? source == MacOSLocalTrialSource.vscode : catalog.revision == source.revision) {
            return .testAttempt
        }
        #endif
        return .browseOnly
    }

    public static func source(slug: String, installed: RaycastStoreSource?,
                              detail: RaycastStoreSource?, catalog: RaycastPublicCatalog.Index?) -> RaycastStoreSource? {
        // Installed provenance must never silently advance with the public catalog.
        if let installed, installed.slug == slug { return installed }
        #if KEYLANE_LOCAL_STORE_TEST
        // The alias is reviewed only at this revision. Never move an installed receipt.
        if slug == MacOSLocalTrialSource.vscode.slug {
            return catalog?.slugs.contains(slug) == true ? MacOSLocalTrialSource.vscode : nil
        }
        #endif
        if let detail, detail.slug == slug { return detail }
        guard let catalog else { return nil }
        return try? RaycastStoreSource(slug: slug, catalog: catalog)
    }
}

import Foundation

/// App-owned, exact source/manifest identity. Never created from guest metadata.
package struct MacOSReviewedManifestIdentity: Equatable, Sendable {
    package let source: RaycastStoreSource
    package let author: String
    package let manifestName: String
    package let manifestSHA256: String

    package init(source: RaycastStoreSource, author: String, manifestName: String, manifestSHA256: String) throws {
        guard MacOSReviewedRaycastCommand.entry(for: source) != nil, !author.isEmpty, !manifestName.isEmpty,
              manifestSHA256.count == 64, manifestSHA256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw RaycastStoreArtifactSeal.Failure.identity
        }
        self.source = source; self.author = author; self.manifestName = manifestName; self.manifestSHA256 = manifestSHA256
    }
    #if KEYLANE_LOCAL_STORE_TEST
    fileprivate init(vscode: RaycastStoreSource) {
        source = vscode
        author = "thomas"
        manifestName = "visual-studio-code"
        manifestSHA256 = "339faac2942b64c7d659b4d2fd7e498306eb37a856685da1c4d4bea36cd399d4"
    }
    #endif
    /// Display identity is obtained only after the same byte-exact reviewed check
    /// used by build and seal. It never selects the source repository path.
    package func listingIdentity(source: RaycastStoreSource, manifest: RaycastExtensionManifest,
                                 bytes: Data) -> RaycastPublicCatalog.ListingIdentity? {
        guard Self.accepts(source: source, manifest: manifest, bytes: bytes, binding: self) else { return nil }
        return RaycastPublicCatalog.ListingIdentity(owner: author, name: manifestName)
    }
    package static func accepts(source: RaycastStoreSource, manifest: RaycastExtensionManifest,
                                bytes: Data, binding: Self?) -> Bool {
        #if KEYLANE_LOCAL_STORE_TEST
        if MacOSLocalTrialSource.reserved(slug: source.slug, manifest: manifest) {
            return binding == MacOSLocalTrialSource.manifestIdentity &&
                MacOSLocalTrialSource.matches(slug: source.slug, revision: source.revision, manifest: manifest) &&
                MacOSExtensionBuild.hash(bytes) == binding?.manifestSHA256
        }
        #endif
        guard let binding else { return manifest.name == source.slug }
        let reviewedIDs = Set(MacOSReviewedRaycastCommand.commands(for: source).map(\.commandID))
        return binding.source == source && manifest.author == binding.author && manifest.name == binding.manifestName &&
            MacOSExtensionBuild.hash(bytes) == binding.manifestSHA256 && !manifest.commands.isEmpty &&
            manifest.commands.allSatisfy { reviewedIDs.contains($0.id) }
    }
}

#if KEYLANE_LOCAL_STORE_TEST
package enum MacOSLocalTrialSource {
    package static let vscode: RaycastStoreSource = {
        let slug = "visual-studio-code-recent-projects"
        return try! RaycastStoreSource(slug: slug, catalog: .init(
            revision: "26ba75a7134b77d455eef3c294d7b6c93ad83f77", slugs: [slug]))
    }()
    package static let manifestIdentity = MacOSReviewedManifestIdentity(vscode: vscode)
    private static let commandIDs = Set(["index", "open-with-vscode", "open-new-window", "extensions",
        "install-extension", "commandpalette", "open-agents-window"].map { "extension:raycast:thomas/visual-studio-code/" + $0 })

    // Reserve both the repository path and the command namespace, including for same-name packages.
    static func reserved(slug: String, manifest: RaycastExtensionManifest) -> Bool {
        slug == vscode.slug || (manifest.author == manifestIdentity.author && manifest.name == manifestIdentity.manifestName)
    }

    static func matches(slug: String, revision: String, manifest: RaycastExtensionManifest) -> Bool {
        guard reserved(slug: slug, manifest: manifest) else { return manifest.name == slug }
        return slug == vscode.slug && revision == vscode.revision &&
            manifest.author == manifestIdentity.author && manifest.name == manifestIdentity.manifestName &&
            !manifest.commands.isEmpty && manifest.commands.allSatisfy { commandIDs.contains($0.id) }
    }
}
#endif

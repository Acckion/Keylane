import Foundation

/// Explicit same-revision command additions. An update cannot silently drop
/// existing commands or replace their grants.
package enum MacOSReviewedStoreUpdates {
    package static func additions(_ installation: RaycastStoreInstallation) -> [String] {
        let source = installation.source
        let installed = Set(installation.manifest.commands.map(\.id))
        if source.slug == MacOSReviewedIdentifierGeneration.slug, source.revision == MacOSReviewedIdentifierGeneration.revision {
            return MacOSReviewedRaycastCommand.commands(for: source).filter { !installed.contains($0.commandID) }.map(\.commandID)
        }
        if source.slug == MacOSReviewedJSONFormat.slug, source.revision == MacOSReviewedJSONFormat.revision {
            let form = MacOSReviewedJSONFormat.entry.commandID
            let clipboard = MacOSReviewedJSONFormat.clipboard.commandID
            let selection = MacOSReviewedJSONFormat.selection.commandID
            guard installed == [form] || installed == [form, clipboard] || installed == [form, clipboard, selection] else { return [] }
            return [clipboard, selection, MacOSReviewedJSONFormat.lines.commandID].filter { !installed.contains($0) }
        }
        return []
    }

    static func accepts(_ current: RaycastStoreInstallation, replacement: RaycastExtensionManifest) -> Bool {
        let added = additions(current)
        guard !added.isEmpty else { return false }
        return Set(replacement.commands.map(\.id)) == Set(current.manifest.commands.map(\.id)).union(added)
    }
}

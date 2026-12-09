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
        if source.slug == MacOSReviewedBatch18.dice, source.revision == MacOSReviewedBatch18.revision {
            let prefix = "extension:raycast:yonbergman/dice-and-coin/"
            guard installed == [prefix + "toss-coin", prefix + "throw-dice"] else { return [] }
            return [MacOSReviewedCustomDice.commandID]
        }
        if source.slug == MacOSReviewedJSONFormat.slug, source.revision == MacOSReviewedJSONFormat.revision {
            let form = MacOSReviewedJSONFormat.entry.commandID
            let clipboard = MacOSReviewedJSONFormat.clipboard.commandID
            let selection = MacOSReviewedJSONFormat.selection.commandID
            let lines = MacOSReviewedJSONFormat.lines.commandID
            let prior: [String] = [form, clipboard, selection, lines, MacOSReviewedJSONFormat.form.commandID]
            guard (1...prior.count).contains(installed.count),
                  installed == Set(prior.prefix(installed.count)) else { return [] }
            return (prior + [MacOSReviewedJSONFormat.selectionPreview.commandID]).filter { !installed.contains($0) }
        }
        return []
    }

    static func accepts(_ current: RaycastStoreInstallation, replacement: RaycastExtensionManifest) -> Bool {
        let added = additions(current)
        guard !added.isEmpty else { return false }
        return Set(replacement.commands.map(\.id)) == Set(current.manifest.commands.map(\.id)).union(added)
    }
}

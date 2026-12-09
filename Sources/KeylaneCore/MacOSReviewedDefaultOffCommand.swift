import Foundation

/// A manifest default-off flag is not by itself permission to publish a command.
enum MacOSReviewedDefaultOffCommand {
    static func supports(_ command: RaycastExtensionManifest.Command) -> Bool {
        MacOSReviewedChangeCase.supports(command) || MacOSReviewedCustomDice.supports(command)
    }

    static func permitsOptIn(_ command: RaycastExtensionManifest.Command, source: RaycastStoreSource) -> Bool {
        MacOSReviewedChangeCase.permitsOptIn(command, source: source) ||
            MacOSReviewedCustomDice.permitsOptIn(command, source: source)
    }
}

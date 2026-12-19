import Foundation

/// The stored activation is distinct from installation enablement. Startup
/// must not create a menu solely because the installation can be launched.
package enum MacOSReviewedMenuActivation {
    private static func key(_ commandID: String) -> String { "store-menu:" + commandID + ".activated" }

    package static func remember(_ commandID: String, preferences: UserDefaults) {
        preferences.set(true, forKey: key(commandID))
    }

    package static func forget(_ commandID: String, preferences: UserDefaults) {
        preferences.removeObject(forKey: key(commandID))
        preferences.removeObject(forKey: "menuBar.visible.store-menu:" + commandID)
    }

    package static func shouldRestore(_ commandID: String, installationEnabled: Bool, preferences: UserDefaults) -> Bool {
        installationEnabled && preferences.bool(forKey: key(commandID))
    }
}

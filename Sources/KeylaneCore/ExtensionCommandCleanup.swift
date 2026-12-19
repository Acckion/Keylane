import Foundation

/// Persist only command identifiers, never argument values or preferences.
/// Replay only against a complete, successfully restored installation inventory.
@MainActor package struct ExtensionCommandCleanup {
    private let defaults: UserDefaults
    private let key: String

    package init(defaults: UserDefaults, profile: String) {
        self.defaults = defaults
        key = "extensionStore.retiringCommands.v1." + profile
    }

    private var pending: Set<String> {
        Set((defaults.stringArray(forKey: key) ?? []).filter { $0.hasPrefix("extension:raycast:") })
    }

    package func stage(_ installation: RaycastStoreInstallation) {
        let prefix = "extension:raycast:" + installation.manifest.author + "/" + installation.manifest.name + "/"
        let commands = installation.manifest.commands.map(\.id).filter { $0.hasPrefix(prefix) }
        defaults.set(pending.union(commands).sorted(), forKey: key)
    }

    package func replay(keeping live: Set<String>, remove: (Set<String>) -> Bool) {
        let recorded = pending
        guard !recorded.isEmpty else { return }
        let retired = recorded.subtracting(live)
        if retired.isEmpty || remove(retired) {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(retired.sorted(), forKey: key)
        }
    }
}

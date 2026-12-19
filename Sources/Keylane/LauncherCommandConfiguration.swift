import Combine
import Foundation

final class ExtensionBackgroundPreferences: ObservableObject {
    private let defaults: UserDefaults
    let objectWillChange = ObservableObjectPublisher()
    let changes = PassthroughSubject<String, Never>()

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func key(_ id: String) -> String { "store-background." + id }
    func enabled(_ id: String) -> Bool { defaults.bool(forKey: key(id)) }

    func setEnabled(_ enabled: Bool, for id: String) {
        guard defaults.object(forKey: key(id)) as? Bool != enabled else { return }
        objectWillChange.send()
        defaults.set(enabled, forKey: key(id))
        changes.send(id)
    }

    func forget(_ ids: Set<String>) {
        let stored = ids.filter { defaults.object(forKey: key($0)) != nil }
        guard !stored.isEmpty else { return }
        objectWillChange.send()
        for id in stored { defaults.removeObject(forKey: key(id)) }
        for id in stored { changes.send(id) }
    }

    func userRunSucceeded(_ id: String) {
        guard defaults.object(forKey: key(id)) == nil else { return }
        setEnabled(true, for: id)
    }
}

/// Search publication is independent of execution, shortcuts and background work.
final class ExtensionSearchVisibility: ObservableObject {
    let objectWillChange = ObservableObjectPublisher()
    private let defaults: UserDefaults
    private static let hiddenKey = "extensionStore.hiddenSearchCommands"
    private static let globalKey = "extensionStore.showInSearch"
    private var hidden: Set<String>
    let changes = PassthroughSubject<Set<String>?, Never>()
    var showsExtensions: Bool {
        didSet {
            guard oldValue != showsExtensions else { return }
            defaults.set(showsExtensions, forKey: Self.globalKey)
            changes.send(nil)
            objectWillChange.send()
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        hidden = Set(defaults.stringArray(forKey: Self.hiddenKey) ?? [])
        showsExtensions = defaults.object(forKey: Self.globalKey) as? Bool ?? true
    }

    func isShown(_ id: String) -> Bool { !hidden.contains(id) }
    func publishes(_ id: String) -> Bool { showsExtensions && isShown(id) }

    func setShown(_ visible: Bool, ids: Set<String>) {
        let affected = visible ? ids.intersection(hidden) : ids.subtracting(hidden)
        guard !affected.isEmpty else { return }
        if visible { hidden.subtract(affected) } else { hidden.formUnion(affected) }
        defaults.set(hidden.sorted(), forKey: Self.hiddenKey)
        changes.send(affected)
        objectWillChange.send()
    }
}

struct CommandSettingsDestination {
    let extensionPage: String
    let commandPage: String
    let aliasKey: String
}

struct CommandActionEditor {
    enum Kind { case shortcut, alias }

    static let configureActionID = "configure-command"
    let kind: Kind
    let entry: Entry
    let aliasKey: String
}

class SettingsSearchControls: ObservableObject {
    @Published var query = ""
    @Published var searchPresented = false

    func dismissSearch() {
        query = ""
        searchPresented = false
    }
}

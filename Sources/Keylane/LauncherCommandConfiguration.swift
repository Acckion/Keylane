import Combine
import Foundation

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

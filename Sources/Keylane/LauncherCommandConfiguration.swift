import Combine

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

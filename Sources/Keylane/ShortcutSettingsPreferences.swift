import Combine
import SwiftUI
import KeylaneCore

extension DynamicCommandSettings {
    init<Item: Identifiable, Icon: View>(
        model: Model,
        items: @escaping () -> [Item],
        title: KeyPath<Item, String>,
        commandID: KeyPath<Item, String>,
        aliasKey: KeyPath<Item, String>? = nil,
        settingsPage: String? = nil,
        updates: @escaping () -> [AnyPublisher<Void, Never>],
        entry: @escaping (Item, Model) -> CommandSettingsEntry<Icon>
    ) {
        self.init(updates: updates, commandNames: {
            items().map { item in
                ShortcutCommandName(id: item[keyPath: commandID], title: item[keyPath: title],
                                    aliasKey: aliasKey.map { item[keyPath: $0] })
            }
        }, matchingList: { [weak model] matches in
            let allItems = items()
            let visible = matches.map { predicate in
                allItems.filter { item in
                    predicate(item[keyPath: title], item[keyPath: commandID], aliasKey.map { item[keyPath: $0] })
                }
            } ?? allItems
            guard !visible.isEmpty else { return nil }
            return { showsColumns in
                guard let model else { return AnyView(EmptyView()) }
                return AnyView(CommandSettingsList(items: visible, id: \.id, showsColumns: showsColumns, showsBackground: false,
                                                   revealCommandID: commandID) {
                    entry($0, model)
                })
            }
        }, settingsPage: settingsPage)
    }
}

class SettingsSearchControls: ObservableObject {
    @Published var query = ""
    @Published var searchPresented = false

    func dismissSearch() {
        query = ""
        searchPresented = false
    }
}

final class ShortcutSettingsControls: SettingsSearchControls {
    @Published var category: String?
}

struct SettingsToolbarSearch: View {
    let title: String
    @ObservedObject var selection: SettingsSearchControls
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            if selection.searchPresented {
                SettingsSearchField(text: $selection.query, placeholder: title + "…", floating: true,
                                    autofocus: true, endEditing: {
                                        if selection.query.isEmpty { selection.searchPresented = false }
                                    }, cancel: selection.dismissSearch)
                    .padding(.horizontal, 9)
                    .frame(width: 158, height: 36)
                    .glassEffect(.regular, in: Capsule())
            } else {
                Button { selection.searchPresented = true } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 36, height: 36)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle())
                .accessibilityLabel(title)
                .help(title)
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.20), value: selection.searchPresented)
        .onDisappear(perform: selection.dismissSearch)
    }
}

struct ShortcutSettingsToolbar: View {
    let groups: [ShortcutCommandGroup]
    let navigation: String
    @ObservedObject var selection: ShortcutSettingsControls
    let showKeyboard: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            SettingsToolbarSearch(title: "搜索快捷键", selection: selection)
            ShortcutSettingsCategoryFilter(groups: groups, navigation: navigation, selection: selection)
            Button(action: showKeyboard) {
                Image(systemName: "keyboard")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 36, height: 36)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: Circle())
            .accessibilityLabel("快捷键键盘")
            .help("快捷键键盘")
        }
    }
}

struct ShortcutSettingsCategoryFilter: View {
    let groups: [ShortcutCommandGroup]
    let navigation: String
    @ObservedObject var selection: ShortcutSettingsControls
    @AppStorage("hiddenShortcutSettingsGroups") private var hiddenGroupIDs = ""
    @State private var categoryFilterOpen = false
    @State private var categoryQuery = ""

    var body: some View {
        let hidden = Set(hiddenGroupIDs.split(separator: "\n").map(String.init))
        let all = ResultFilterOption(id: "all", title: "全部分类", symbol: "list.bullet")
        let options = [all] + groups.filter { !hidden.contains($0.id.rawValue) }.map {
            ResultFilterOption(id: $0.id.rawValue, title: $0.title, symbol: $0.symbol)
        }
        let current = options.first { $0.id == selection.category } ?? all
        return Button {
            categoryQuery = ""
            categoryFilterOpen.toggle()
        } label: {
            Image(systemName: current.symbol)
                .font(.system(size: 16, weight: .medium))
                .frame(width: 36, height: 36)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Circle())
        .help("筛选：\(current.title)")
        .accessibilityLabel("筛选：\(current.title)")
        .popover(isPresented: $categoryFilterOpen, arrowEdge: .top) {
            VStack(spacing: 0) {
                ResultFilterPanel(selection: current.id,
                                  options: ResultFilterPanel.matches(options, query: categoryQuery),
                                  query: $categoryQuery, searchPlaceholder: "搜索分类…",
                                  emptyTitle: "没有匹配分类", navigation: navigation,
                                  choose: { option in
                                      selection.category = option.id == all.id ? nil : option.id
                                      categoryFilterOpen = false
                                  }, dismiss: { categoryFilterOpen = false })
                if !hidden.isEmpty {
                    Divider()
                    Menu("恢复隐藏分组") {
                        ForEach(groups.filter { hidden.contains($0.id.rawValue) }, id: \.id) { item in
                            Button(item.title) {
                                hiddenGroupIDs = hidden.subtracting([item.id.rawValue]).sorted().joined(separator: "\n")
                            }
                        }
                        Button("恢复全部") { hiddenGroupIDs = "" }
                    }
                    .padding(10)
                }
            }
        }
    }
}

/// Ordinary folding state belongs to this page, not to a reveal occurrence.
struct ShortcutSettingsGroupDisclosure {
    private(set) var expanded: Set<String> = [SystemActionsModule.id.rawValue]
    private(set) var collapsedWhileSearching: Set<String> = []

    func isExpanded(_ id: String, searching: Bool) -> Bool {
        searching ? !collapsedWhileSearching.contains(id) : expanded.contains(id)
    }

    mutating func setExpanded(_ value: Bool, for id: String, searching: Bool) {
        if searching {
            if value { collapsedWhileSearching.remove(id) } else { collapsedWhileSearching.insert(id) }
        } else {
            if value { expanded.insert(id) } else { expanded.remove(id) }
        }
    }

    mutating func searchChanged() { collapsedWhileSearching.removeAll() }
}

struct ShortcutSettingsPreferences: View {
    let model: Model
    @StateObject private var observation: ViewObservation
    @AppStorage("hiddenShortcutSettingsGroups") private var hiddenGroupIDs = ""
    @Environment(\.settingsRevealRequest) private var revealRequest
    @State private var disclosure: ShortcutSettingsGroupDisclosure
    @ObservedObject var selection: ShortcutSettingsControls

    init(model: Model, selection: ShortcutSettingsControls, disclosure: ShortcutSettingsGroupDisclosure = .init()) {
        self.model = model
        self.selection = selection
        _disclosure = State(initialValue: disclosure)
        _observation = StateObject(wrappedValue: ViewObservation([
            ViewObservation.changes(model.$aliases),
            ViewObservation.changes(model.$bindings),
            ViewObservation.changes(model.$disabledCommands)
        ] + (model.launcherModules?.shortcutSettingsUpdates() ?? [])))
    }

    private var groups: [ShortcutCommandGroup] { model.launcherModules?.shortcutCommandGroups ?? [] }
    private var hiddenGroups: Set<String> { Set(hiddenGroupIDs.split(separator: "\n").map(String.init)) }
    private var search: String { selection.query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func owningGroup(in groups: [ShortcutCommandGroup]) -> ModuleID? {
        guard let command = revealRequest?.command, command.page == "hotkeys" else { return nil }
        let commandID = command.id
        return groups.first { group in
            if group.binding?.id == commandID.rawValue || group.commands.contains(where: { $0.declaration.id == commandID }) {
                return true
            }
            return model.launcherModules?.moduleOwningCommand(commandID) == group.id
                && group.dynamicCommands?.commandNames().contains(where: { $0.id == commandID.rawValue }) == true
        }?.id
    }

    var body: some View {
        let searchTerm = search
        let hidden = hiddenGroups
        let groups = self.groups
        let revealGroup = owningGroup(in: groups)
        let visibleGroups = groups.compactMap { group -> VisibleGroup? in
            let id = group.id.rawValue
            let occurrence = group.id == revealGroup ? revealRequest?.occurrence : nil
            guard occurrence != nil || (!hidden.contains(id) && (selection.category == nil || selection.category == id)) else {
                return nil
            }
            // Expose the real row in the same render pass that consumes the
            // reveal. Do not write expansion, category or hidden preferences.
            let isExpanded = occurrence != nil || disclosure.isExpanded(id, searching: !searchTerm.isEmpty)
            let query = occurrence != nil ? "" : searchTerm
            let content = isExpanded || !query.isEmpty ? matchingContent(for: group, query: query) : nil
            guard query.isEmpty || content != nil else { return nil }
            return VisibleGroup(group: group, isExpanded: isExpanded, content: content, revealOccurrence: occurrence)
        }
        return SettingsPageSections {
            ForEach(visibleGroups, id: \.group.id) { visible in
                groupCard(visible)
            }
            if visibleGroups.isEmpty, groups.allSatisfy({ hidden.contains($0.id.rawValue) }) {
                ContentUnavailableView("所有分组已隐藏", systemImage: "keyboard")
            } else if !searchTerm.isEmpty, visibleGroups.isEmpty {
                ContentUnavailableView.search(text: searchTerm)
            }
        }
        .background {
            Button("搜索快捷键") { selection.searchPresented = true }
                .keyboardShortcut("f", modifiers: .command)
                .hidden()
                .accessibilityHidden(true)
        }
        .settingsAnchor(.hotkeys)
        .onAppear { if let id = selection.category { disclosure.setExpanded(true, for: id, searching: false) } }
        .onChange(of: selection.category) { _, id in
            if let id { disclosure.setExpanded(true, for: id, searching: false) }
        }
        .onChange(of: groups.map(\.id)) { _, ids in
            if let category = selection.category, !ids.contains(ModuleID(rawValue: category)) {
                selection.category = nil
            }
        }
        .onChange(of: search) { _, _ in disclosure.searchChanged() }
    }

    private func setHidden(_ id: String, _ hidden: Bool) {
        var ids = hiddenGroups
        if hidden {
            ids.insert(id)
            if selection.category == id { selection.category = nil }
        } else { ids.remove(id) }
        hiddenGroupIDs = ids.sorted().joined(separator: "\n")
    }

    private struct VisibleGroup {
        let group: ShortcutCommandGroup
        let isExpanded: Bool
        let content: GroupContent?
        let revealOccurrence: UUID?
    }

    private struct GroupContent {
        let binding: ShortcutSettingsBinding?
        let commands: [LauncherModule.Command]
        let dynamicList: ((Bool) -> AnyView)?
    }

    private func matchingContent(for group: ShortcutCommandGroup, query: String) -> GroupContent? {
        func matches(_ title: String, _ commandID: String, _ aliasKey: String?) -> Bool {
            query.isEmpty || title.localizedCaseInsensitiveContains(query)
                || model.aliases[aliasKey ?? commandID]?.localizedCaseInsensitiveContains(query) == true
                || model.bindings[commandID]?.keycaps.joined().localizedCaseInsensitiveContains(query) == true
        }
        let binding = group.binding.flatMap { matches($0.title, $0.id, nil) ? $0 : nil }
        let commands = group.commands.filter {
            matches($0.declaration.title, $0.declaration.id.rawValue, nil)
        }
        let dynamicList = group.dynamicCommands?.matchingList(query.isEmpty ? nil : matches)
        guard binding != nil || !commands.isEmpty || dynamicList != nil else { return nil }
        return GroupContent(binding: binding, commands: commands, dynamicList: dynamicList)
    }

    @ViewBuilder private func commandList(_ content: GroupContent) -> some View {
        if let binding = content.binding {
            let row = SettingsGroup {
                SettingsShortcutBindingRow(title: binding.title, shortcut: model.bindings[binding.id],
                                           symbol: binding.symbol, appearance: .hoverOnly) {
                    model.setShortcut(binding.id, value: $0)
                }
            }
            if let request = revealRequest, request.command?.id.rawValue == binding.id {
                row.modifier(SettingsCommandReveal(request: request))
                    .preference(key: SettingsCommandRowPresence.self, value: [request.occurrence])
            } else {
                row
            }
        }
        if !content.commands.isEmpty {
            CommandSettingsList(items: content.commands, id: \.declaration.id, showsColumns: true, showsBackground: false) {
                $0.commandSettingsEntry(model: model)
            }
        }
        if let dynamicList = content.dynamicList {
            if !content.commands.isEmpty { CommandSettingsListDivider() }
            dynamicList(content.commands.isEmpty)
        }
    }

    private func groupCard(_ visible: VisibleGroup) -> some View {
        let group = visible.group
        let id = group.id.rawValue
        let isExpanded = visible.isExpanded
        return SettingsCard(layout: .flush) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Button {
                        disclosure.setExpanded(!isExpanded, for: id, searching: !search.isEmpty)
                        if let occurrence = visible.revealOccurrence { model.dismissCommandSettingsReveal(occurrence) }
                    } label: {
                        HStack(spacing: 8) {
                            SettingsIcon(symbol: group.symbol, size: 18, artwork: ModuleArtwork.module(group.id))
                            SettingsTitle(group.title)
                            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                .font(.caption.weight(.semibold))
                            Spacer(minLength: 0)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityValue(isExpanded ? "已展开" : "已折叠")
                    SettingsIconButton("隐藏\(group.title)分组", symbol: "minus", compact: true) {
                        setHidden(id, true)
                        if let occurrence = visible.revealOccurrence { model.dismissCommandSettingsReveal(occurrence) }
                    }
                }.padding(.horizontal, 14).frame(minHeight: SettingsRowsLayout.rowHeight)
                if isExpanded {
                    if let content = visible.content { commandList(content) }
                    else { CommandSettingsEmptyState(message: "暂无命令") }
                }
            }
        }
    }
}


/// Generic settings for extensions that only need command configuration.
struct ExtensionCommandPreferences: View {
    let model: Model
    let commands: [LauncherModule.Command]
    let emptyMessage: String
    let disclosure: ((LauncherModule.Command) -> CommandSettingsDisclosure?)?
    @StateObject private var observation: ViewObservation

    init(model: Model, commands: [LauncherModule.Command], emptyMessage: String = "暂无命令",
         disclosure: ((LauncherModule.Command) -> CommandSettingsDisclosure?)? = nil) {
        self.model = model
        self.commands = commands
        self.emptyMessage = emptyMessage
        self.disclosure = disclosure
        _observation = StateObject(wrappedValue: ViewObservation([
            ViewObservation.changes(model.$aliases),
            ViewObservation.changes(model.$bindings),
            ViewObservation.changes(model.$disabledCommands)
        ] + commands.compactMap { command in
            command.settingsEnabled.flatMap { _ in command.permission?.settingsUpdates }
        }))
    }

    var body: some View {
        CommandSettingsList(items: commands, id: \.declaration.id, emptyMessage: emptyMessage, showsColumns: true,
                            usesFixedRowHeights: !commands.contains { $0.settingsEnabled != nil && $0.permission != nil },
                            disclosure: disclosure) {
            $0.commandSettingsEntry(model: model)
        }
    }
}

private extension LauncherModule.Command {
    func commandSettingsEntry(model: Model) -> CommandSettingsEntry<SettingsIcon> {
        let id = declaration.id.rawValue
        let enabled: Binding<Bool>? = id == "settings" ? nil :
            settingsEnabled ?? Binding(
                get: { !model.disabledCommands.contains(id) },
                set: { value in
                    if value { model.disabledCommands.remove(id) }
                    else { model.disabledCommands.insert(id) }
                }
            )
        var entry = CommandSettingsEntry(title: declaration.title, model: model, commandID: declaration.id,
                                    isEnabled: enabled) {
            SettingsIcon(symbol: declaration.symbol,
                         artwork: ModuleArtwork.command(declaration.id, settingsPage: declaration.settingsPage,
                                                        moduleID: model.launcherModules?.moduleOwningCommand(declaration.id)))
        }
        if settingsEnabled != nil { entry.permission = permission }
        return entry
    }
}

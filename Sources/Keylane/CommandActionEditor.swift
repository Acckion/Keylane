import AppKit
import KeylaneCore
import SwiftUI

extension CommandActionEditor {
    var title: String { kind == .shortcut ? "更新快捷键" : "更新别名" }
    var height: CGFloat { kind == .shortcut ? 366 : 174 }

    func shortcutMenu(model: Model, back: @escaping () -> Void) -> ShortcutRecorder.LauncherMenu {
        let commandID = entry.commandID
        return .init(save: { shortcut in
            guard model.launcherModules?.canBindFromShortcutKeyboard(commandID) == true else {
                throw ShortcutManager.Failure("该命令当前不可绑定快捷键。")
            }
            try model.updateShortcut(commandID.rawValue, value: shortcut)
            model.error = ""
        }, back: back)
    }
}

extension Model {
    func commandConfigurationActions(for entry: Entry, destination: CommandSettingsDestination) -> [LauncherAction] {
        let id = entry.commandID
        let aliasKey = destination.aliasKey
        let canUpdateShortcut = launcherModules?.canBindFromShortcutKeyboard(id) == true
        var children: [LauncherAction] = [
            .init(id: "open-command-settings", title: "打开命令设置", icon: "gearshape") { [weak self] in
                self?.openCommandSettings(entry, destination: destination)
            },
            .init(id: "update-command-shortcut", title: "更新快捷键…", icon: "keyboard",
                  submenu: .init(title: "更新快捷键", items: [],
                                 commandEditor: .init(kind: .shortcut, entry: entry, aliasKey: aliasKey)),
                  group: 1, enabled: canUpdateShortcut),
            .init(id: "update-command-alias", title: "更新别名…", icon: "text.cursor",
                  submenu: .init(title: "更新别名", items: [],
                                 commandEditor: .init(kind: .alias, entry: entry, aliasKey: aliasKey)),
                  group: 1)
        ]
        if bindings[id.rawValue] != nil {
            children.append(.init(id: "delete-command-shortcut", title: "删除快捷键", icon: "trash",
                                  group: 2, destructive: true) { [weak self] in
                self?.setShortcut(id.rawValue, value: nil)
            })
        }
        if aliases[aliasKey]?.isEmpty == false {
            children.append(.init(id: "delete-command-alias", title: "删除别名", icon: "trash",
                                  group: 2, destructive: true) { [weak self] in
                self?.setAlias(aliasKey, value: "")
            })
        }
        var actions: [LauncherAction] = [
            .init(id: CommandActionEditor.configureActionID, title: "编辑命令…", icon: "gearshape",
                  shortcut: .init(",", modifiers: [.command, .shift]),
                  submenu: .init(title: "编辑命令", items: children), group: 1),
            .init(id: "configure-extension", title: "编辑扩展", icon: "puzzlepiece.extension",
                  shortcut: .init(",", modifiers: [.command, .option]), group: 1) { [weak self] in
                self?.openSettings(page: destination.extensionPage)
            }
        ]
        if id.rawValue.hasPrefix("extension:raycast:"),
           let installation = extensionStore.activeInstallation(commandID: id.rawValue) {
            let owner = installation.id.uuidString, generation = installation.generation
            actions.append(.init(id: "hide-extension-command", title: "从主搜索中隐藏", icon: "eye.slash",
                                 shortcut: .init("h", modifiers: [.command, .shift]), group: 1) { [weak self] in
                guard let store = self?.extensionStore,
                      store.activeInstallation(commandID: id.rawValue, id: owner, generation: generation) != nil else { return }
                store.searchVisibility.setShown(false, ids: [id.rawValue])
            })
        }
        return actions
    }
}

struct CommandActionEditorPanel: View {
    let editor: CommandActionEditor
    let model: Model
    let back: () -> Void

    private func icon() -> AnyView {
        model.launcherModules?.artwork(for: editor.entry) ?? AnyView(Image(systemName: editor.entry.symbol))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(editor.title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16).padding(.vertical, 12)
            if editor.kind == .shortcut {
                ShortcutRecorder(shortcut: model.bindings[editor.entry.commandID.rawValue], title: editor.entry.name,
                                 icon: icon, presentation: .launcherMenu,
                                 launcherMenu: editor.shortcutMenu(model: model, back: back))
            } else {
                CommandAliasEditor(title: editor.entry.name, icon: icon(), alias: model.aliases[editor.aliasKey] ?? "",
                                   back: back) { alias in
                    model.setAlias(editor.aliasKey, value: alias)
                    back()
                }
            }
        }
        .frame(width: LauncherActionListPanel.width, height: editor.height, alignment: .topLeading)
    }
}

private struct CommandAliasEditor: View {
    let title: String
    let icon: AnyView
    let back: () -> Void
    let save: (String) -> Void
    @State private var alias: String
    @FocusState private var focused: Bool

    init(title: String, icon: AnyView, alias: String, back: @escaping () -> Void, save: @escaping (String) -> Void) {
        self.title = title
        self.icon = icon
        self.back = back
        self.save = save
        _alias = State(initialValue: alias)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("输入别名", text: $alias)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit { if !SearchField.isComposing { save(alias) } }
                    .onReceive(NotificationCenter.default.publisher(for: NSControl.textDidBeginEditingNotification)) { note in
                        guard focused, let field = note.object as? NSTextField,
                              let fieldEditor = field.currentEditor(), fieldEditor.string == alias else { return }
                        fieldEditor.selectAll(nil)
                    }
                if !alias.isEmpty {
                    Button(role: .destructive) { alias = ""; focused = true } label: {
                        Image(systemName: "trash").foregroundStyle(.red)
                    }
                    .buttonStyle(.plain).accessibilityLabel("清空别名")
                }
            }
            .padding(10)
            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(focused ? 0.24 : 0.10)))
            .padding(.horizontal, 16)
            .frame(maxHeight: .infinity)
            Divider()
            HStack(spacing: 7) {
                icon.frame(width: 20, height: 20).accessibilityHidden(true)
                Text(title).lineLimit(1)
                Spacer(minLength: 6)
                Button(alias.isEmpty ? "返回" : "清空", action: clearOrBack).buttonStyle(.plain)
                Keycap(text: "Esc")
                Button("保存") { save(alias) }.buttonStyle(.plain)
                Keycap(text: "↩")
            }
            .font(.system(size: 13, weight: .medium))
            .padding(16)
        }
        .onExitCommand { if !SearchField.isComposing { clearOrBack() } }
        .task { focused = true }
    }

    private func clearOrBack() {
        if alias.isEmpty { back() }
        else { alias = ""; focused = true }
    }
}

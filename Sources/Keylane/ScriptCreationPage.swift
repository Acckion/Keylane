import KeylaneCore
import SwiftUI

struct ScriptCreationPage: View {
    @ObservedObject var controller: ScriptCommandsController
    let back: () -> Void
    let cancel: () -> Void
    private enum PickerField: Equatable { case template, mode, argument(UUID) }
    @State private var openPicker: PickerField?
    @FocusState private var focus: String?

    var body: some View {
        ScrollViewReader { scroll in
            form.onChange(of: controller.creationErrorRevision) { _, _ in
                guard let target = controller.creationErrorTarget else { return }
                let id = focusID(target)
                scroll.scrollTo(id, anchor: .center)
                focus = id
            }
        }
    }

    private var form: some View {
        LauncherCreationForm(back: back, spacing: 16) { EmptyView() } fields: {
            LauncherCreationField("模板", detail: runtimeRequirement) {
                LauncherCreationPicker(label: "模板", selection: $controller.template, values: ScriptTemplate.allCases, open: pickerBinding(.template), choiceID: \.rawValue, title: \.title)
            }
            LauncherCreationField("模式") {
                LauncherCreationPicker(label: "模式", selection: $controller.draft.mode, values: ScriptMetadata.Mode.allCases,
                                       open: pickerBinding(.mode), choiceID: \.rawValue) { mode in
                    switch mode {
                    case .silent: "静默 · Silent"
                    case .compact: "精简 · Compact"
                    case .fullOutput: "完整输出 · Full Output"
                    case .inline: "行内 · Inline"
                    }
                }
            }
            field("标题", "命令标题", $controller.draft.title, errorTarget: .title)
            field("描述", "命令用途", $controller.draft.description)
            field("包名称", "例如：开发工具", $controller.draft.packageName)
            LauncherCreationField("") {
                VStack(alignment: .leading, spacing: 8) {
                    LauncherFormCheckbox("运行前确认", isOn: $controller.draft.needsConfirmation)
                    LauncherFormCheckbox("带参数", isOn: $controller.includeArgument)
                        .disabled(controller.draft.mode == .inline)
                }
                .toggleStyle(.checkbox)
            }
            if controller.draft.mode == .inline {
                field("刷新间隔", "例如：1m", $controller.draft.refreshTime, detail: "至少 10 秒。首次手动运行后才会自动刷新。", errorTarget: .refresh)
            } else if controller.includeArgument {
                ForEach(Array(controller.draftArgumentIDs.enumerated()), id: \.element) { index, id in
                    let argument = argumentBinding(id)
                    LauncherCreationField("参数 \(index + 1)") {
                        VStack(alignment: .leading, spacing: 8) {
                            LauncherCreationControl(focused: focus == focusID(.argumentPlaceholder(id)),
                                                    invalid: controller.creationErrorTarget == .argumentPlaceholder(id)) {
                                LauncherFormTextEntry("占位提示", text: argument.placeholder)
                                    .focused($focus, equals: focusID(.argumentPlaceholder(id)))
                            }
                            .id(focusID(.argumentPlaceholder(id)))
                            if controller.creationErrorTarget == .argumentPlaceholder(id) {
                                LauncherFormMessage(controller.creationError, role: .error)
                            }
                            LauncherCreationPicker(label: "类型", selection: argument.type,
                                values: [.text, .password, .dropdown], open: pickerBinding(.argument(id)), choiceID: \.rawValue) { kind in
                                switch kind {
                                case .text: "文字"
                                case .password: "密码"
                                case .dropdown: "下拉菜单"
                                }
                            }
                            LauncherFormCheckbox("可选参数", isOn: Binding(get: { argument.wrappedValue.optional == true }, set: { argument.wrappedValue.optional = $0 }))
                            LauncherFormCheckbox("百分号编码", isOn: Binding(get: { argument.wrappedValue.percentEncoded == true }, set: { argument.wrappedValue.percentEncoded = $0 }))
                            if argument.wrappedValue.type == .dropdown {
                                LauncherCreationControl(focused: focus == focusID(.argumentChoices(id)),
                                                        invalid: controller.creationErrorTarget == .argumentChoices(id)) {
                                    LauncherFormTextEntry("选项，用英文逗号分隔", text: choiceBinding(id))
                                        .focused($focus, equals: focusID(.argumentChoices(id)))
                                }
                                .id(focusID(.argumentChoices(id)))
                                if controller.creationErrorTarget == .argumentChoices(id) {
                                    LauncherFormMessage(controller.creationError, role: .error)
                                }
                            }
                            Button("移除此参数", role: .destructive) {
                                guard let current = controller.draftArgumentIndex(id: id) else { return }
                                if openPicker == .argument(id) { openPicker = nil }
                                controller.removeDraftArgument(at: current)
                            }.buttonStyle(.plain)
                        }.toggleStyle(.checkbox)
                    }
                }
                if controller.draft.arguments.count < 3 {
                    LauncherCreationField("") {
                        Button("添加参数", systemImage: "plus") {
                            controller.addDraftArgument()
                        }.buttonStyle(.bordered)
                    }
                }
            }
            LauncherFormSeparator()
            field("作者", "作者名称", $controller.draft.author)
            field("作者链接", "网站或联系地址", $controller.draft.authorURL)
            field("图标", "Emoji、图片路径或 HTTPS 链接", $controller.draft.icon)
            field("深色图标", "可选", $controller.draft.iconDark)
            field("工作目录", "默认使用脚本所在目录", $controller.draft.currentDirectoryPath)
            if !controller.creationError.isEmpty && controller.creationErrorTarget == nil {
                LauncherCreationField("") {
                    LauncherFormMessage(controller.creationError, role: .error)
                }
            }
        }
        .task { focus = "标题" }
        .onChange(of: controller.includeArgument) { _, enabled in
            if enabled, controller.draft.arguments.isEmpty { controller.addDraftArgument() }
            if !enabled, case .argument = openPicker { openPicker = nil }
        }
        .onChange(of: controller.draft.mode) { _, mode in
            if mode == .inline { controller.includeArgument = false }
        }
        .onExitCommand {
            guard !SearchField.isComposing else { return }
            if openPicker != nil { openPicker = nil }
            else { cancel() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .launcherHidden)) { _ in openPicker = nil }
    }

    private func focusID(_ target: ScriptCommandsController.CreationErrorTarget) -> String {
        switch target {
        case .title: return "标题"
        case .refresh: return "刷新间隔"
        case .argumentPlaceholder(let id): return "placeholder-" + id.uuidString
        case .argumentChoices(let id): return "choices-" + id.uuidString
        }
    }

    private func argumentBinding(_ id: UUID) -> Binding<ScriptMetadata.Argument> {
        Binding(get: {
            guard let index = controller.draftArgumentIndex(id: id) else { return .init(placeholder: "") }
            return controller.draft.arguments[index]
        }, set: { value in
            guard let index = controller.draftArgumentIndex(id: id) else { return }
            controller.draft.arguments[index] = value
        })
    }

    private func choiceBinding(_ id: UUID) -> Binding<String> {
        Binding(get: {
            guard let index = controller.draftArgumentIndex(id: id) else { return "" }
            return controller.draftChoiceText[index]
        }, set: { value in
            guard let index = controller.draftArgumentIndex(id: id) else { return }
            controller.draftChoiceText[index] = value
        })
    }

    private func pickerBinding(_ field: PickerField) -> Binding<Bool> {
        Binding(get: { openPicker == field }, set: { showing in
            if showing { openPicker = field }
            else if openPicker == field { openPicker = nil }
        })
    }

    private var runtimeRequirement: String? {
        switch controller.template {
        case .typescript: "需要支持 TypeScript 类型擦除的 Node.js（例如 22.18 或 24 LTS）。"
        case .go: "需要本机安装 Go。"
        case .csharp: "需要 .NET 10 SDK 或更新版本。"
        default: nil
        }
    }

    private func field(_ title: String, _ prompt: String, _ text: Binding<String>, detail: String? = nil,
                       errorTarget: ScriptCommandsController.CreationErrorTarget? = nil) -> some View {
        let invalid = errorTarget != nil && controller.creationErrorTarget == errorTarget
        return LauncherCreationField(title, detail: detail, error: invalid ? controller.creationError : nil) {
            LauncherCreationControl(focused: focus == title, invalid: invalid) {
                LauncherFormTextEntry(prompt, text: text).focused($focus, equals: title)
            }
        }.id(title)
    }
}

struct ScriptArtwork: View {
    let script: ScriptCommand
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let metadata = script.metadata
        let value = colorScheme == .dark && metadata?.iconDark.isEmpty == false ? metadata?.iconDark : metadata?.icon
        if let value, let url = URL(string: value), url.scheme?.lowercased() == "https" {
            AsyncImage(url: url) { image in image.resizable().scaledToFit() } placeholder: { fallback }
        } else if let value, !value.isEmpty {
            let path = (value as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: path, relativeTo: script.url.deletingLastPathComponent())
            if ["png", "jpg", "jpeg"].contains(url.pathExtension.lowercased()), let image = NSImage(contentsOf: url) {
                Image(nsImage: image).resizable().scaledToFit()
            } else if value.count <= 4, value.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || $0.value == 0xFE0F }) {
                Text(value).font(.system(size: 19))
            } else {
                fallback
            }
        } else {
            fallback
        }
    }

    private var fallback: some View {
        SettingsIcon(symbol: "terminal", artwork: ModuleArtwork.settings("script-commands"))
    }
}

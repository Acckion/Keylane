import KeylaneCore
import SwiftUI

struct DynamicArgumentsForm: View {
    let title: String
    let arguments: [DynamicTemplate.Argument]
    @Binding var values: [String: String]
    let error: String?
    let back: () -> Void
    var cancel: (() -> Void)? = nil
    let submit: () -> Void
    @FocusState private var focused: String?
    @State private var openPicker: String?

    var body: some View {
        LauncherCreationForm(back: back) {
            Text(title).font(.headline)
        } fields: {
            ForEach(arguments) { argument in
                LauncherCreationField(argument.title) {
                    if argument.options.isEmpty {
                        LauncherCreationControl(focused: focused == argument.id) {
                            LauncherFormTextEntry(argument.defaultValue ?? "必填", text: value(for: argument),
                                                  accessibilityTitle: argument.title)
                                .focused($focused, equals: argument.id)
                                .onSubmit {
                                    if let next = arguments.drop(while: { $0.id != argument.id }).dropFirst().first {
                                        focused = next.id
                                    } else { submit() }
                                }
                        }
                    } else {
                        choicePicker(argument)
                    }
                }
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
        }
        .task { focused = arguments.first?.id }
        .onExitCommand {
            guard !SearchField.isComposing else { return }
            if let openPicker {
                self.openPicker = nil
                focused = openPicker
            } else { (cancel ?? back)() }
        }
    }

    private func choicePicker(_ argument: DynamicTemplate.Argument) -> some View {
        let choices = [""] + argument.options
        let current = value(for: argument).wrappedValue
        let selectedIndex = choices.firstIndex(of: current)
        let options = choices.enumerated().map { index, choice in
            ResultFilterOption(id: String(index), title: index == 0 ? (argument.defaultValue ?? "请选择") : choice, symbol: "", searchID: "")
        }
        return LauncherFormChoicePicker(id: "dynamic-argument-" + argument.id, label: argument.title,
            displayTitle: selectedIndex.map { options[$0].title } ?? "",
            options: options, selectedIDs: selectedIndex.map { [String($0)] } ?? [],
            open: Binding(get: { openPicker == argument.id }, set: { showing in
                if showing { openPicker = argument.id }
                else if openPicker == argument.id { openPicker = nil }
            }), fieldFocus: $focused, focusID: argument.id) { selected in
                guard let index = Int(selected), choices.indices.contains(index) else { return }
                value(for: argument).wrappedValue = choices[index]
            }
    }

    private func value(for argument: DynamicTemplate.Argument) -> Binding<String> {
        Binding(get: { values[argument.id, default: ""] }, set: { values[argument.id] = $0 })
    }
}

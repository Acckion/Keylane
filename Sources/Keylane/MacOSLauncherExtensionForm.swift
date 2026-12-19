import AppKit
import KeylaneCore
import SwiftUI

extension MacOSReviewedViewSession.FormSnapshot.Field.Option {
    var menuTitle: String {
        guard let group, !group.isEmpty else { return title }
        return group + " · " + title
    }
}

extension MacOSReviewedViewSession.FormSnapshot.Field {
    func choiceLabel(_ selection: MacOSReviewedViewSession.FieldValue) -> String {
        let choices = options ?? []
        switch selection {
        case .tags(let ids):
            let titles = Dictionary(uniqueKeysWithValues: choices.map { ($0.value, $0.title) })
            let selected = ids.compactMap { titles[$0] }
            return selected.isEmpty ? placeholder ?? "选择标签" : selected.joined(separator: "、")
        default:
            return choices.first { $0.value == selection.text }?.menuTitle ?? placeholder ?? "请选择"
        }
    }
}

struct MacOSLauncherExtensionForm: View {
    typealias Session = MacOSReviewedViewSession
    let form: Session.FormSnapshot
    let values: [String: Session.FieldValue]
    let change: (String, Session.FieldValue) -> Void
    let focusChanged: (String?, String?) -> Void
    let open: (String) -> Void
    let submit: () -> Void
    let selectFiles: (String) -> Void
    let clearFiles: (String) -> Void
    let selectedFiles: [String: [String]]
    @FocusState private var focused: String?

    @State private var didAutofocus = false
    @State private var appliedFocusRequest = 0

    private var requestedField: Session.FormSnapshot.Field? {
        form.fields.filter { $0.focusRequest != nil }.max { ($0.focusRequest ?? 0) < ($1.focusRequest ?? 0) }
    }
    private var initialField: String? {
        form.fields.first { $0.input && $0.autoFocus == true }?.id
            ?? form.fields.first { $0.kind == .text && $0.autoFocus != false }?.id
    }
    private struct FocusIntent: Equatable {
        let revision: Int?
        let initial: String?
    }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(form.fields) { field in
                        VStack(alignment: .leading, spacing: 5) {
                            if let title = field.kind == .checkbox ? field.checkboxGroupTitle : (field.kind == .description ? nil : field.title) { Text(title).font(VisualStyle.rowText.weight(.medium)) }
                            control(field)
                            if field.kind != .description, let info = field.info {
                                Text(info).foregroundStyle(.secondary).font(.caption)
                            }
                            if let error = field.error { Text(error).foregroundStyle(.red).font(.caption) }
                            if let link = field.link, Session.ArtworkAccess.webLink(link) != nil {
                                Button(field.linkText ?? link) { open(link) }.buttonStyle(.link)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .id(field.id)
                    }
                }
                .padding(.horizontal, 20).padding(.bottom, VisualStyle.launcherEdgeInset)
            }
            .launcherScrollInsets().launcherScrollEdgeFade()
            .onSubmit(submit)
            .onChange(of: focused, focusChanged)
            .task(id: FocusIntent(revision: requestedField?.focusRequest, initial: initialField)) {
                if let field = requestedField, let request = field.focusRequest, request > appliedFocusRequest {
                    appliedFocusRequest = request
                    didAutofocus = true
                    if focused != field.id {
                        scroll.scrollTo(field.id)
                        focused = field.id
                    }
                } else if !didAutofocus, let initialField {
                    didAutofocus = true
                    if focused == nil { focused = initialField }
                }
            }
        }
    }

    private func value(_ field: Session.FormSnapshot.Field) -> Session.FieldValue { values[field.id] ?? field.initial }

    private func text(_ field: Session.FormSnapshot.Field) -> Binding<String> {
        Binding(get: { value(field).text }, set: { change(field.id, .text($0)) })
    }

    @ViewBuilder
    private func control(_ field: Session.FormSnapshot.Field) -> some View {
        switch field.kind {
        case .text: TextField(field.placeholder ?? "", text: text(field)).focused($focused, equals: field.id)
        case .password: SecureField(field.placeholder ?? "", text: text(field)).focused($focused, equals: field.id)
        case .area:
            ExtensionFormTextArea(text: text(field), placeholder: field.placeholder, markdown: field.enableMarkdown == true)
                .font(VisualStyle.rowText).frame(minHeight: 76, maxHeight: 130)
                .focused($focused, equals: field.id).accessibilityLabel(field.title ?? "多行文本")
        case .checkbox:
            Toggle(field.title ?? "", isOn: Binding(get: {
                if case .toggle(let flag) = value(field) { return flag }
                return false
            }, set: { change(field.id, .toggle($0)) })).focused($focused, equals: field.id)
        case .dropdown:
            let selection = value(field)
            Menu {
                ForEach(field.options ?? []) { option in
                    Button {
                        if selection.text != option.value { change(field.id, .text(option.value)) }
                    } label: {
                        if selection.text == option.value {
                            Label(option.menuTitle, systemImage: "checkmark")
                        } else {
                            Text(option.menuTitle)
                        }
                    }
                }
            } label: {
                Text(field.choiceLabel(selection))
            }
            .accessibilityLabel(field.title ?? "请选择")
            .accessibilityValue(field.choiceLabel(selection))
            .focused($focused, equals: field.id)
        case .tags:
            Menu {
                ForEach(field.options ?? []) { option in
                    Toggle(option.menuTitle, isOn: Binding(get: {
                        if case .tags(let ids) = value(field) { return ids.contains(option.value) }
                        return false
                    }, set: { enabled in
                        var ids: [String] = []
                        if case .tags(let current) = value(field) { ids = current }
                        ids.removeAll { $0 == option.value }
                        if enabled, ids.count < 16 { ids.append(option.value) }
                        change(field.id, .tags(ids))
                    }))
                }
            } label: {
                Text(field.choiceLabel(value(field)))
            }.focused($focused, equals: field.id)
        case .date:
            if let date = field.date {
                ExtensionDateControl(date: date, value: text(field), focus: $focused, fieldID: field.id)
            }
        case .description:
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if let title = field.title {
                    Text(verbatim: title).font(VisualStyle.sectionText).foregroundStyle(.secondary)
                }
                Text(verbatim: field.info ?? "").font(VisualStyle.rowText).foregroundStyle(.secondary)
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
        case .separator: Divider()
        case .file:
            if field.filePicker != nil {
                HStack {
                    Text(selectedFiles[field.id]?.joined(separator: "、") ?? "未选择文件")
                        .foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Button("选择…") { selectFiles(field.id) }.focused($focused, equals: field.id)
                    if selectedFiles[field.id]?.isEmpty == false {
                        Button("清除") { clearFiles(field.id) }
                    }
                }
            } else {
                Text("此扩展未获文件选择权限").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct ExtensionFormTextArea: View {
    @Binding var text: String
    let placeholder: String?
    let markdown: Bool
    @State private var selection: TextSelection?

    var body: some View {
        TextEditor(text: $text, selection: $selection)
            .overlay(alignment: .topLeading) {
                if text.isEmpty, let placeholder, !placeholder.isEmpty {
                    Text(placeholder)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .onKeyPress(keys: ["b", "i"], phases: .down) { key in
                guard markdown, key.modifiers == .command,
                      (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true,
                      let selection, case .selection(let range) = selection.indices,
                      range.lowerBound.samePosition(in: text.utf16) != nil,
                      range.upperBound.samePosition(in: text.utf16) != nil,
                      let edit = MacOSReviewedMarkdownEditing.wrap(text, selection: NSRange(range, in: text),
                                                                 style: key.key == "b" ? .bold : .italic),
                      let applied = Range(edit.selection, in: edit.text) else { return .ignored }
                text = edit.text
                self.selection = TextSelection(range: applied)
                return .handled
            }
    }
}

struct ExtensionDateControl: View {
    let date: MacOSReviewedViewSession.DateField
    @Binding var value: String
    var focus: FocusState<String?>.Binding? = nil
    var fieldID: String? = nil

    var body: some View {
        let start = date.min.flatMap(date.parse) ?? .distantPast
        let end = date.max.flatMap(date.parse) ?? .distantFuture
        HStack {
            let picker = DatePicker(selection: Binding(get: { date.parse(value) ?? min(max(Date(), start), end) },
                                          set: { value = date.string($0) }),
                       in: start...end, displayedComponents: date.dayOnly ? [.date] : [.date, .hourAndMinute]) {
                Text("日期")
            }.labelsHidden()
                .environment(\.timeZone, date.dayOnly ? .gmt : .current)
            if let focus, let fieldID { picker.focused(focus, equals: fieldID) }
            else { picker }
            if !value.isEmpty { Button("清除") { value = "" }.buttonStyle(.borderless) }
            else { Button("选定") { value = date.string(min(max(Date(), start), end)) }.buttonStyle(.borderless) }
        }
    }
}

struct ExtensionDatePopover: View {
    let date: MacOSReviewedViewSession.DateField
    let title: String
    let submit: (String) -> Void
    let cancel: () -> Void
    @State private var value = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            ExtensionDateControl(date: date, value: $value)
            HStack {
                Button("取消", action: cancel).keyboardShortcut(.cancelAction)
                Button("确认") { submit(value) }.keyboardShortcut(.defaultAction)
            }
        }.padding(16)
    }
}

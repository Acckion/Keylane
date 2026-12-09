import AppKit
import KeylaneCore
import SwiftUI

struct MacOSLauncherExtensionForm: View {
    typealias Session = MacOSReviewedViewSession
    let form: Session.FormSnapshot
    let values: [String: Session.FieldValue]
    let change: (String, Session.FieldValue) -> Void
    let focusChanged: (String?, String?) -> Void
    let open: (String) -> Void
    let submitTextField: () -> Void
    let selectFiles: (String) -> Void
    let clearFiles: (String) -> Void
    let selectedFiles: [String: [String]]
    var pickerVisibilityChanged: (Bool) -> Void = { _ in }
    var pickerDismissal: Int = 0
    var errorRevealRequest: Int = 0
    var artworkAccess: Session.ArtworkAccess?
    var artworkCache: ExtensionPageImageCache?
    @State private var fallbackArtworkCache = ExtensionPageImageCache()
    @State private var openPicker: String?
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
    private var firstInvalidField: Session.FormSnapshot.Field? {
        form.fields.first { $0.input && $0.error != nil }
    }
    private struct FocusIntent: Equatable {
        let requestedID: String?
        let revision: Int?
        let initial: String?
    }

    var body: some View {
        ScrollViewReader { scroll in
            LauncherFormScrollContent(spacing: 0) {
                if let field = firstInvalidField {
                    LauncherCreationField("") {
                        Button("定位到首个错误字段", systemImage: "exclamationmark.circle") {
                            reveal(field, scroll: scroll)
                        }.buttonStyle(.link)
                    }
                }
                ForEach(Array(form.fields.enumerated()), id: \.element.id) { index, field in
                    Group {
                        if field.kind == .separator { LauncherFormSeparator() }
                        else {
                            LauncherCreationField(
                                field.kind == .checkbox ? field.checkboxGroupTitle ?? "" : field.title ?? "",
                                detail: field.kind == .description ? nil : field.info,
                                error: field.error.map { $0.isEmpty ? "请检查此字段。" : $0 },
                                presentation: field.kind == .description ? .description : field.kind == .checkbox ? .checkbox : .standard
                            ) {
                                VStack(alignment: .leading, spacing: 5) {
                                    control(field)
                                    if let link = field.link, Session.ArtworkAccess.webLink(link) != nil {
                                        LauncherFormAccessoryLink(field.linkText ?? link) { open(link) }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.top, rowSpacing(at: index, field: field))
                    .id(field.id)
                }
            }
            .onChange(of: focused, focusChanged)
            .onChange(of: form.fields.filter(\.input).map(\.id)) { _, ids in
                if let focused, !ids.contains(focused) { self.focused = nil }
            }
            .onChange(of: errorRevealRequest) { _, _ in
                if let field = firstInvalidField { reveal(field, scroll: scroll) }
            }
            .onChange(of: openPicker) { _, value in pickerVisibilityChanged(value != nil) }
            .onChange(of: pickerDismissal) { _, _ in openPicker = nil }
            .onChange(of: form.fields.filter { $0.kind == .dropdown || $0.kind == .tags || $0.kind == .date }.map(\.id)) { _, ids in
                if let openPicker, !ids.contains(openPicker) { self.openPicker = nil }
            }
            .onDisappear { pickerVisibilityChanged(false) }
            .task(id: FocusIntent(requestedID: requestedField?.id, revision: requestedField?.focusRequest, initial: initialField)) {
                if let field = requestedField, let request = field.focusRequest, request > appliedFocusRequest {
                    appliedFocusRequest = request
                    didAutofocus = true
                    reveal(field, scroll: scroll)
                } else if !didAutofocus, let initialField {
                    didAutofocus = true
                    if focused == nil { focused = initialField }
                }
            }
        }
    }

    private func rowSpacing(at index: Int, field: Session.FormSnapshot.Field) -> CGFloat {
        guard index > 0 else { return firstInvalidField == nil ? 0 : LauncherFormLayoutMetrics.rowSpacing }
        let previous = form.fields[index - 1].kind
        if field.kind == .separator || previous == .separator { return LauncherFormLayoutMetrics.separatorSpacing }
        if field.kind == .checkbox {
            if previous == .checkbox { return LauncherFormLayoutMetrics.checkboxSpacing }
            if previous == .description { return LauncherFormLayoutMetrics.separatorSpacing }
        }
        return LauncherFormLayoutMetrics.rowSpacing
    }

    private func reveal(_ field: Session.FormSnapshot.Field, scroll: ScrollViewProxy) {
        openPicker = nil
        scroll.scrollTo(field.id, anchor: .center)
        focused = field.id
    }

    private func submitSingleLine() {
        if !SearchField.isComposing { submitTextField() }
    }

    private func value(_ field: Session.FormSnapshot.Field) -> Session.FieldValue { values[field.id] ?? field.initial }

    private func text(_ field: Session.FormSnapshot.Field) -> Binding<String> {
        Binding(get: { value(field).text }, set: { change(field.id, .text($0)) })
    }

    private func pickerBinding(_ id: String) -> Binding<Bool> {
        Binding(get: { openPicker == id }, set: { isOpen in
            if isOpen { openPicker = id }
            else if openPicker == id { openPicker = nil }
        })
    }

    private func pickerOptions(_ field: Session.FormSnapshot.Field) -> [ResultFilterOption] {
        (field.options ?? []).map { option in
            .init(id: option.value, title: option.title, symbol: "",
                  customIcon: option.icon.map { AnyView(ExtensionPageIcon(artwork: $0,
                      access: artworkAccess, cache: artworkCache ?? fallbackArtworkCache, size: 18)) },
                  keywords: option.group.map { [$0] } ?? [], sectionTitle: option.group)
        }
    }

    @ViewBuilder
    private func control(_ field: Session.FormSnapshot.Field) -> some View {
        switch field.kind {
        case .text:
            LauncherCreationControl(focused: focused == field.id, invalid: field.error != nil) {
                LauncherFormTextEntry(field.placeholder ?? "", text: text(field))
                    .focused($focused, equals: field.id)
                    .onSubmit(submitSingleLine)
            }
        case .password:
            LauncherCreationControl(focused: focused == field.id, invalid: field.error != nil) {
                LauncherFormPasswordEntry(field.placeholder ?? "", text: text(field))
                    .textFieldStyle(.plain).focused($focused, equals: field.id).onSubmit(submitSingleLine)
            }
        case .area:
            LauncherCreationControl(focused: focused == field.id, invalid: field.error != nil) {
                ExtensionFormTextArea(text: text(field), markdown: field.enableMarkdown == true,
                                      placeholder: field.placeholder ?? "")
                    .font(VisualStyle.rowText).frame(minHeight: 76, maxHeight: 130)
                    .focused($focused, equals: field.id).accessibilityLabel(field.title ?? "多行文本")
            }
        case .checkbox:
            LauncherFormCheckbox(field.title ?? "", isOn: Binding(get: {
                if case .toggle(let flag) = value(field) { return flag }
                return false
            }, set: { change(field.id, .toggle($0)) })).focused($focused, equals: field.id)
        case .dropdown:
            let current = value(field).text
            let options = pickerOptions(field)
            let selected = options.first { $0.id == current }
            LauncherFormChoicePicker(id: field.id, label: field.title ?? "选择",
                displayTitle: selected?.title ?? field.placeholder ?? "未选择",
                options: [.init(id: "", title: "未选择", symbol: "")] + options,
                selectedIDs: [current], open: pickerBinding(field.id), displayIcon: selected?.customIcon) { id in
                    guard id != current else { return }
                    change(field.id, .text(id))
                }.focused($focused, equals: field.id)
        case .tags:
            let ids = if case .tags(let current) = value(field) { current } else { [String]() }
            let options = pickerOptions(field)
            let display = options.filter { ids.contains($0.id) }.map(\.title).joined(separator: "、")
            LauncherFormChoicePicker(id: field.id, label: field.title ?? "选择标签",
                displayTitle: display.isEmpty ? field.placeholder ?? "" : display,
                options: options, selectedIDs: Set(ids), open: pickerBinding(field.id), keepsOpen: true) { id in
                    var updated = ids
                    if let index = updated.firstIndex(of: id) { updated.remove(at: index) }
                    else if updated.count < 16 { updated.append(id) }
                    guard updated != ids else { return }
                    change(field.id, .tags(updated))
                }.focused($focused, equals: field.id)
        case .date:
            if let date = field.date {
                ExtensionFormDateField(date: date, value: text(field),
                                       placeholder: field.placeholder ?? "选择日期",
                                       invalid: field.error != nil, open: pickerBinding(field.id))
                    .focused($focused, equals: field.id)
            }
        case .description: if let info = field.info { AIConversationMarkdownBody(text: info, allowsLinks: false) }
        case .separator: EmptyView()
        case .file:
            if field.filePicker != nil {
                LauncherCreationControl(focused: focused == field.id) {
                    LauncherFormFileSelection(names: selectedFiles[field.id] ?? []) {
                        Button("选择…") { selectFiles(field.id) }.focused($focused, equals: field.id)
                        if selectedFiles[field.id]?.isEmpty == false {
                            Button("清除") { clearFiles(field.id) }
                        }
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
    let markdown: Bool
    let placeholder: String
    @State private var selection: TextSelection?

    var body: some View {
        LauncherFormTextArea(text: $text, selection: $selection, placeholder: placeholder)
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

/// A form field keeps an unset date visibly empty. Selection stays in a local
/// draft until confirmation, while the existing wire conversion remains owned by
/// the reviewed session's date definition.
private struct ExtensionFormDateField: View {
    let date: MacOSReviewedViewSession.DateField
    @Binding var value: String
    let placeholder: String
    let invalid: Bool
    @Binding var open: Bool
    @State private var pending = Date()
    @FocusState private var triggerFocused: Bool

    private var start: Date { date.min.flatMap(date.parse) ?? .distantPast }
    private var end: Date { date.max.flatMap(date.parse) ?? .distantFuture }
    private var timeZone: TimeZone { date.dayOnly ? .gmt : .current }

    private var display: String {
        guard let selected = date.parse(value) else { return placeholder }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = date.dayOnly ? .none : .short
        formatter.timeZone = timeZone
        return formatter.string(from: selected)
    }

    var body: some View {
        LauncherCreationControl(focused: open || triggerFocused, invalid: invalid) {
            HStack(spacing: 8) {
                Button {
                    pending = date.parse(value) ?? min(max(Date(), start), end)
                    open = true
                } label: {
                    HStack {
                        Image(systemName: date.dayOnly ? "calendar" : "clock").accessibilityHidden(true)
                        Text(display).foregroundStyle(value.isEmpty ? .secondary : .primary)
                            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: open ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable()
                .focused($triggerFocused)
                .accessibilityLabel(placeholder)
                .accessibilityValue(display)
                .popover(isPresented: $open, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 12) {
                        // The numeric editor allows direct year entry for birthdays.
                        DatePicker("日期", selection: $pending, in: start...end,
                                   displayedComponents: date.dayOnly ? [.date] : [.date, .hourAndMinute])
                            .labelsHidden()
                        DatePicker("选择日期", selection: $pending, in: start...end, displayedComponents: .date)
                            .datePickerStyle(.graphical)
                            .labelsHidden()
                        HStack {
                            Spacer()
                            Button("取消") { open = false }.keyboardShortcut(.cancelAction)
                            Button("确认") {
                                value = date.string(min(max(pending, start), end))
                                open = false
                            }.keyboardShortcut(.defaultAction)
                        }
                    }
                    .environment(\.timeZone, timeZone)
                    .padding(16)
                }
                if !value.isEmpty {
                    Button("清除日期", systemImage: "xmark") { value = "" }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.bordered)
                        .help("清除日期")
                }
            }
        }
        .onChange(of: open) { wasOpen, isOpen in
            if wasOpen && !isOpen { triggerFocused = true }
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
            let picker = LauncherFormDatePicker("日期",
                selection: Binding(get: { date.parse(value) ?? min(max(Date(), start), end) },
                                   set: { value = date.string($0) }),
                bounds: start...end,
                components: date.dayOnly ? [.date] : [.date, .hourAndMinute],
                timeZone: date.dayOnly ? .gmt : .current)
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

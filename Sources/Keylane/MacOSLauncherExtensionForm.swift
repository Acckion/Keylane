import KeylaneCore
import SwiftUI

struct MacOSLauncherExtensionForm: View {
    typealias Session = MacOSReviewedViewSession
    let form: Session.FormSnapshot
    let values: [String: Session.FieldValue]
    let change: (String, Session.FieldValue) -> Void
    let blur: (String, Session.FieldValue) -> Void
    let open: (String) -> Void
    let submit: () -> Void
    let selectFiles: (String) -> Void
    let clearFiles: (String) -> Void
    let selectedFiles: [String: [String]]
    @FocusState private var focused: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(form.fields) { field in
                    VStack(alignment: .leading, spacing: 5) {
                        if field.kind != .checkbox, let title = field.title { Text(title).font(VisualStyle.rowText.weight(.medium)) }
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
                }
            }
            .padding(.horizontal, 20).padding(.bottom, VisualStyle.launcherEdgeInset)
        }
        .launcherScrollInsets().launcherScrollEdgeFade()
        .onSubmit(submit)
        .onChange(of: focused) { previous, _ in
            if let previous, let field = form.fields.first(where: { $0.id == previous }), field.observesBlur,
               field.kind != .password { blur(previous, values[previous] ?? field.initial) }
        }
        .task(id: form.fields.first(where: { $0.autoFocus == true })?.id) {
            if let focus = form.fields.first(where: { $0.autoFocus == true || $0.kind == .text })?.id { focused = focus }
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
            TextEditor(text: text(field)).font(VisualStyle.rowText).frame(minHeight: 76, maxHeight: 130)
                .focused($focused, equals: field.id).accessibilityLabel(field.title ?? "多行文本")
        case .checkbox:
            Toggle(field.title ?? "", isOn: Binding(get: {
                if case .toggle(let flag) = value(field) { return flag }
                return false
            }, set: { change(field.id, .toggle($0)) }))
        case .dropdown:
            Picker(field.title ?? "", selection: text(field)) {
                Text("未选择").tag("")
                ForEach(field.options ?? []) { option in
                    Text(option.group.map { $0 + " · " + option.title } ?? option.title).tag(option.value)
                }
            }.labelsHidden()
        case .tags:
            Menu {
                ForEach(field.options ?? []) { option in
                    Toggle(option.title, isOn: Binding(get: {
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
                let ids = if case .tags(let ids) = value(field) { ids } else { [String]() }
                Text(ids.isEmpty ? field.placeholder ?? "选择标签" : (field.options ?? []).filter { ids.contains($0.value) }.map(\.title).joined(separator: "、"))
            }
        case .date: if let date = field.date { ExtensionDateControl(date: date, value: text(field)) }
        case .description: if let info = field.info { AIConversationMarkdownBody(text: info, allowsLinks: false) }
        case .separator: Divider()
        case .file:
            if field.filePicker != nil {
                HStack {
                    Text(selectedFiles[field.id]?.joined(separator: "、") ?? "未选择文件")
                        .foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Button("选择…") { selectFiles(field.id) }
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

struct ExtensionDateControl: View {
    let date: MacOSReviewedViewSession.DateField
    @Binding var value: String

    var body: some View {
        let start = date.min.flatMap(date.parse) ?? .distantPast
        let end = date.max.flatMap(date.parse) ?? .distantFuture
        HStack {
            DatePicker(selection: Binding(get: { date.parse(value) ?? min(max(Date(), start), end) },
                                          set: { value = date.string($0) }),
                       in: start...end, displayedComponents: date.dayOnly ? [.date] : [.date, .hourAndMinute]) {
                Text("日期")
            }.labelsHidden()
                .environment(\.timeZone, date.dayOnly ? .gmt : .current)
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

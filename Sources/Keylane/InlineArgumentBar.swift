import AppKit
import KeylaneCore
import SwiftUI

extension InlineArgument {
    func displayWidth(_ value: String) -> CGFloat {
        let display = secure ? String(repeating: "•", count: min(value.count, 60))
            : choices.first { $0.value == value }?.title ?? value
        func measure(_ text: String) -> CGFloat {
            ceil((String(text.prefix(80)) as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 18)]).width)
        }
        return min(390, max(48, measure(title) + 16, measure(display) + 21) + (choices.isEmpty ? 0 : 18))
    }
}

struct InlineFieldRow<Content: View>: View {
    let fields: [InlineArgument]
    let values: [String]
    @ViewBuilder let content: (Int) -> Content

    var body: some View {
        GeometryReader { geometry in
            let preferred = fields.indices.map { fields[$0].displayWidth(values.indices.contains($0) ? values[$0] : "") }
            let widths = InlineArgument.widths(preferred, available: geometry.size.width)
            HStack(spacing: 7) {
                ForEach(fields.indices, id: \.self) { index in
                    content(index)
                        .frame(width: widths[index], height: 31)
                        .clipped()
                }
            }
        }.frame(height: 31)
    }
}

struct InlineArgumentBar: View {
    let focusRequest: Int
    let returnToQuery: () -> Void
    let fields: [InlineArgument]
    @Binding var values: [String]
    let submit: () -> Void
    let cancel: () -> Void
    @FocusState private var focus: Int?
    @State private var invalid: Int?
    @State private var monitor: Any?

    private func navigate(_ event: NSEvent) -> NSEvent? {
        guard let focus, fields.indices.contains(focus),
              let window = NSApp.keyWindow, window.isKeyWindow,
              event.window == nil || event.window === window,
              !SearchField.isComposing,
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
        let tab = event.keyCode == 48
        let shift = event.modifierFlags.contains(.shift)
        guard tab || (!shift && (event.keyCode == 123 || event.keyCode == 124)) else { return event }
        let left = tab ? shift : event.keyCode == 123
        if !tab && fields[focus].choices.isEmpty {
            guard let editor = window.firstResponder as? NSTextView,
                  editor.selectedRange() == NSRange(location: left ? 0 : editor.string.utf16.count, length: 0)
            else { return event }
        }
        guard let next = InlineArgument.destination(from: focus, count: fields.count, left: left, tab: tab) else { return event }
        if event.isARepeat { return nil }
        if next == -1 {
            self.focus = nil
            returnToQuery()
        } else { self.focus = next }
        return nil
    }

    var body: some View {
        InlineFieldRow(fields: fields, values: values) { index in
            let field = fields[index]
            let value = Binding(get: { values.indices.contains(index) ? values[index] : "" },
                                set: { if values.indices.contains(index) { values[index] = $0; invalid = nil } })
            Group {
                if !field.choices.isEmpty {
                    Picker(field.title, selection: value) {
                        Text(field.title).tag("")
                        ForEach(field.choices.indices, id: \.self) { i in
                            Text(field.choices[i].title).tag(field.choices[i].value)
                        }
                    }.labelsHidden().pickerStyle(.menu).buttonStyle(.plain)
                } else if field.secure {
                    SecureField(field.title, text: value)
                } else {
                    TextField(field.title, text: value)
                }
            }
            .textFieldStyle(.plain)
            .focused($focus, equals: index)
            .accessibilityLabel(field.title)
            .help(field.title + (field.required ? "（必填）" : "（可选）"))
            .padding(.horizontal, 8)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 31, maxHeight: 31)
            .clipped()
            .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(
                invalid == index ? Color.red : Color.primary.opacity(focus == index ? 0.42 : 0)))
        }
        .font(.system(size: 18))
        .onAppear {
            focus = fields.indices.first
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: navigate)
        }
        .onChange(of: focusRequest) { _, _ in focus = fields.indices.first }
        .onDisappear {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
        .onExitCommand { if !SearchField.isComposing { cancel() } }
        .onSubmit {
            guard !SearchField.isComposing, fields.count == values.count else { return }
            if let missing = fields.indices.first(where: { !fields[$0].accepts(values[$0]) }) {
                invalid = missing
                focus = missing
            } else { submit() }
        }
    }
}

import SwiftUI

/// A date is edited locally and delivered only after explicit confirmation.
/// Callers own conversion, range policy, and any effects of a confirmed value.
struct LauncherFormDateSelection: View {
    let title: String
    let placeholder: String
    let selection: Date?
    let bounds: ClosedRange<Date>?
    let components: DatePickerComponents
    let timeZone: TimeZone
    let invalid: Bool
    let allowsClear: Bool
    @Binding var open: Bool
    var fieldFocus: FocusState<String?>.Binding? = nil
    var focusID: String? = nil
    let commit: (Date?) -> Void

    @State private var pending = Date()
    @FocusState private var triggerFocused: Bool

    private func clamped(_ value: Date) -> Date {
        guard let bounds else { return value }
        return min(max(value, bounds.lowerBound), bounds.upperBound)
    }

    private var display: String {
        guard let selection else { return placeholder }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = components.contains(.hourAndMinute) ? .short : .none
        formatter.timeZone = timeZone
        return formatter.string(from: selection)
    }

    var body: some View {
        LauncherCreationControl(focused: open || (fieldFocus.map { $0.wrappedValue == focusID } ?? triggerFocused), invalid: invalid) {
            HStack(spacing: 8) {
                focusedTrigger
                .popover(isPresented: $open, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 12) {
                        LauncherFormDateEditor(title: title, selection: $pending, bounds: bounds,
                                               components: components, timeZone: timeZone)
                        HStack {
                            Spacer()
                            Button("取消") { open = false }.keyboardShortcut(.cancelAction)
                            Button("确认") {
                                commit(clamped(pending))
                                open = false
                            }.keyboardShortcut(.defaultAction)
                        }
                    }
                    .environment(\.timeZone, timeZone)
                    .padding(16)
                }
                if allowsClear && selection != nil {
                    Button("清除日期", systemImage: "xmark") { commit(nil) }
                        .labelStyle(.iconOnly).buttonStyle(.bordered).help("清除日期")
                }
            }
        }
        .onChange(of: open) { wasOpen, isOpen in
            if wasOpen && !isOpen {
                if let fieldFocus, let focusID { fieldFocus.wrappedValue = focusID }
                else { triggerFocused = true }
            }
        }
    }

    @ViewBuilder private var focusedTrigger: some View {
        if let fieldFocus, let focusID {
            trigger.focusable(interactions: .edit).focused(fieldFocus, equals: focusID)
                .onKeyPress(.space) { showPicker(); return .handled }
                .onKeyPress(.downArrow) { showPicker(); return .handled }
        } else {
            trigger.focusable(interactions: .edit).focused($triggerFocused)
                .onKeyPress(.space) { showPicker(); return .handled }
                .onKeyPress(.downArrow) { showPicker(); return .handled }
        }
    }

    private func showPicker() {
        guard !open else { return }
        pending = clamped(selection ?? Date())
        open = true
    }

    private var trigger: some View {
        Button(action: showPicker) {
            HStack {
                Image(systemName: components.contains(.hourAndMinute) ? "clock" : "calendar")
                    .accessibilityHidden(true)
                Text(display).foregroundStyle(selection == nil ? .secondary : .primary)
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: open ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(display)
    }

}

/// Date editing only; the caller owns confirmation and optional values.
struct LauncherFormDateEditor: View {
    let title: String
    @Binding var selection: Date
    let bounds: ClosedRange<Date>?
    let components: DatePickerComponents
    let timeZone: TimeZone

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LauncherFormDatePicker(title, selection: $selection, bounds: bounds,
                                   components: components, timeZone: timeZone)
            graphicalPicker
        }.environment(\.timeZone, timeZone)
    }

    @ViewBuilder private var graphicalPicker: some View {
        if let bounds {
            DatePicker("选择日期", selection: $selection, in: bounds, displayedComponents: .date)
                .datePickerStyle(.graphical).labelsHidden()
        } else {
            DatePicker("选择日期", selection: $selection, displayedComponents: .date)
                .datePickerStyle(.graphical).labelsHidden()
        }
    }
}

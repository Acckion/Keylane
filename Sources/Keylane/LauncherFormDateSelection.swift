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
        LauncherCreationControl(focused: open || triggerFocused, invalid: invalid) {
            HStack(spacing: 8) {
                Button {
                    pending = clamped(selection ?? Date())
                    open = true
                } label: {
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
                .focusable()
                .focused($triggerFocused)
                .accessibilityLabel(title)
                .accessibilityValue(display)
                .popover(isPresented: $open, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 12) {
                        LauncherFormDatePicker(title, selection: $pending, bounds: bounds,
                                               components: components, timeZone: timeZone)
                        graphicalPicker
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
            if wasOpen && !isOpen { triggerFocused = true }
        }
    }

    @ViewBuilder private var graphicalPicker: some View {
        if let bounds {
            DatePicker("选择日期", selection: $pending, in: bounds, displayedComponents: .date)
                .datePickerStyle(.graphical).labelsHidden()
        } else {
            DatePicker("选择日期", selection: $pending, displayedComponents: .date)
                .datePickerStyle(.graphical).labelsHidden()
        }
    }
}

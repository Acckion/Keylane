import AppKit
import SwiftUI
import KeylaneCore

/// Form content for launcher pages. The launcher host supplies the bottom actions.
struct LauncherCreationForm<Accessory: View, Fields: View>: View {
    @Environment(\.creationPickerMenuHosted) private var menuHosted
    let back: () -> Void
    var spacing: CGFloat = 22
    @ViewBuilder let accessory: () -> Accessory
    @ViewBuilder let fields: () -> Fields

    var body: some View {
        ZStack(alignment: .top) {
            LauncherFormScrollContent(spacing: spacing, fields: fields)

            ChromeBlur()
                .frame(height: VisualStyle.launcherTopInset)
                .mask(LinearGradient(colors: [.black.opacity(0.85), .black.opacity(0.7), .clear],
                                     startPoint: .top, endPoint: .bottom))
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            HStack {
                LauncherBackButton(action: back)

                Spacer()
                accessory()
            }
            .padding(VisualStyle.launcherEdgeInset)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(CreationPickerMenuHost(enabled: !menuHosted))
    }
}

/// Shared scrolling surface. The caller supplies window chrome and can wrap
/// this in a ScrollViewReader when its fields request programmatic focus.
struct LauncherFormScrollContent<Fields: View>: View {
    var spacing: CGFloat = 22
    @ViewBuilder let fields: () -> Fields

    var body: some View {
        ScrollView {
            VStack(spacing: spacing, content: fields)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
        }
        .launcherScrollInsets()
        .launcherScrollEdgeFade()
    }
}

private struct CreationPickerMenuHostedKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var creationPickerMenuHosted: Bool {
        get { self[CreationPickerMenuHostedKey.self] }
        set { self[CreationPickerMenuHostedKey.self] = newValue }
    }
}

/// Hosted once above the entire launcher, including its footer. Standalone
/// creation forms provide the same host as a fallback for reusable previews.
struct CreationPickerMenuHost: ViewModifier {
    var enabled = true
    var usesScreenPanel = false
    @Environment(\.keylaneTheme) private var theme
    @ViewBuilder func body(content: Content) -> some View {
        if enabled {
            content.environment(\.creationPickerMenuHosted, true)
                .overlayPreferenceValue(CreationPickerMenuPreference.self) { menu in
                    if let menu {
                        GeometryReader { geometry in
                            let bounds = CGRect(x: VisualStyle.launcherEdgeInset,
                                y: VisualStyle.launcherTopInset + 6,
                                width: max(0, geometry.size.width - VisualStyle.launcherEdgeInset * 2),
                                height: max(0, geometry.size.height - VisualStyle.launcherTopInset - VisualStyle.launcherBottomInset - 12))
                            let trigger = geometry[menu.anchor]
                            let viewport = menu.keepsTriggerVisible
                                ? LauncherPickerMenuGeometry.adjacentViewport(trigger: trigger, viewport: bounds)
                                : bounds
                            let width = min(menu.preferredWidth ?? trigger.width, viewport.width)
                            let rows = LauncherPickerMenuGeometry.visibleRows(in: viewport,
                                chromeHeight: menu.keepsTriggerVisible ? 80 : 66)
                            if usesScreenPanel {
                                CreationPickerScreenHost(menu: menu, trigger: trigger, theme: theme)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else {
                                ZStack(alignment: .topLeading) {
                                    // A real hit target prevents transparent window background
                                    // clicks from reaching the underlying launcher or desktop.
                                    Color.clear.contentShape(Rectangle()).onTapGesture(perform: menu.dismiss)
                                    CreationPickerMenuPlacement(trigger: trigger, viewport: viewport, width: width) {
                                        menu.content(width, rows)
                                            .id(menu.id)
                                            .frame(width: width)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .frame(maxHeight: menu.keepsTriggerVisible ? viewport.height : nil)
                                            .modifier(LauncherMenuSurface(open: true))
                                            .background {
                                                MenuOutsideClickDismissal(presented: true, consumesOutsideClick: true, dismiss: menu.dismiss)
                                            }
                                    }
                                }
                            }
                        }
                    }
                }
        } else { content }
    }
}

private struct CreationPickerMenuPlacement: Layout {
    let trigger: CGRect
    let viewport: CGRect
    let width: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let view = subviews.first else { return }
        let size = view.sizeThatFits(.init(width: width, height: nil))
        let frame = LauncherPickerMenuGeometry.frame(trigger: trigger, menu: size, viewport: viewport)
        view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                   anchor: .topLeading, proposal: .init(width: frame.width, height: frame.height))
    }
}

struct CreationPickerMenu {
    let id: String
    let anchor: Anchor<CGRect>
    var preferredWidth: CGFloat? = nil
    var keepsTriggerVisible = false
    let dismiss: () -> Void
    let content: (CGFloat, Int) -> AnyView
}

struct CreationPickerMenuPreference: PreferenceKey {
    static var defaultValue: CreationPickerMenu? { nil }

    static func reduce(value: inout CreationPickerMenu?, nextValue: () -> CreationPickerMenu?) {
        if let next = nextValue() { value = next }
    }
}

enum LauncherFormLayoutMetrics {
    static let labelWidth: CGFloat = 130
    static let columnGap: CGFloat = 22
    static let controlWidth: CGFloat = 366
    static let rowSpacing: CGFloat = 22
    static let separatorSpacing: CGFloat = 12
    static let checkboxSpacing: CGFloat = 0
}

/// The control column stays centered, with a right-aligned label and optional help below.
struct LauncherCreationField<Control: View>: View {
    enum Presentation {
        case standard, description, checkbox
        var alignment: VerticalAlignment { self == .description ? .firstTextBaseline : .top }
        var labelMinHeight: CGFloat? {
            switch self {
            case .standard: 36
            case .description: nil
            case .checkbox: 22
            }
        }
    }

    let title: String
    var detail: String? = nil
    var error: String? = nil
    var presentation: Presentation
    @ViewBuilder let control: () -> Control

    init(_ title: String, detail: String? = nil, error: String? = nil, presentation: Presentation = .standard,
         @ViewBuilder control: @escaping () -> Control) {
        self.title = title
        self.detail = detail
        self.error = error
        self.presentation = presentation
        self.control = control
    }

    var body: some View {
        HStack(alignment: presentation.alignment, spacing: LauncherFormLayoutMetrics.columnGap) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .frame(width: LauncherFormLayoutMetrics.labelWidth, alignment: .trailing)
                .frame(minHeight: presentation.labelMinHeight)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 7) {
                if title.isEmpty || presentation == .checkbox { control() }
                else { control().accessibilityLabel(title) }
                if let detail { LauncherFormMessage(detail, role: .detail) }
                if let error, !error.isEmpty { LauncherFormMessage(error, role: .error) }
            }
            .frame(width: LauncherFormLayoutMetrics.controlWidth, alignment: .leading)

            Color.clear.frame(width: LauncherFormLayoutMetrics.labelWidth, height: 0)
        }
    }
}

/// Shared outline for a text field or a composite control with a trailing accessory.
struct LauncherCreationControl<Content: View>: View {
    var focused = false
    var invalid = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        content()
            .font(.system(size: 14))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .background(.primary.opacity(0.05), in: shape)
            .overlay {
                shape.strokeBorder(invalid ? Color.red.opacity(focused ? 0.82 : 0.55)
                                   : Color.primary.opacity(focused ? 0.42 : 0.20), lineWidth: focused ? 2 : 1)
                    .allowsHitTesting(false)
            }
    }
}

struct LauncherFormMessage: View {
    enum Role { case detail, error }
    let text: String
    let role: Role

    init(_ text: String, role: Role) {
        self.text = text
        self.role = role
    }

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(role == .error ? Color.red : Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Inset-free text entry for a field with its own shared control surface.
struct LauncherFormTextEntry: View {
    let placeholder: String
    let accessibilityTitle: String?
    @Binding var text: String

    init(_ placeholder: String, text: Binding<String>, accessibilityTitle: String? = nil) {
        self.placeholder = placeholder
        self.accessibilityTitle = accessibilityTitle
        _text = text
    }

    var body: some View {
        if let accessibilityTitle {
            TextField(accessibilityTitle, text: $text, prompt: Text(placeholder)).textFieldStyle(.plain)
        } else {
            TextField(placeholder, text: $text).textFieldStyle(.plain)
        }
    }
}

/// Shared native secure input. Ownership and lifetime of its binding remain with the caller.
struct LauncherFormPasswordEntry: View {
    let placeholder: String
    @Binding var text: String

    init(_ placeholder: String, text: Binding<String>) {
        self.placeholder = placeholder
        _text = text
    }

    var body: some View { SecureField(placeholder, text: $text) }
}

struct LauncherFormNumberEntry: View {
    let title: String
    @Binding var value: Double

    init(_ title: String, value: Binding<Double>) {
        self.title = title
        _value = value
    }

    var body: some View { TextField(title, value: $value, format: .number).textFieldStyle(.plain) }
}

/// Presentation only. Calendar conventions and wire conversion are supplied by the caller.
struct LauncherFormDatePicker: View {
    let title: String
    @Binding var selection: Date
    let bounds: ClosedRange<Date>?
    let components: DatePickerComponents
    let timeZone: TimeZone?

    init(_ title: String, selection: Binding<Date>, bounds: ClosedRange<Date>? = nil,
         components: DatePickerComponents, timeZone: TimeZone? = nil) {
        self.title = title
        _selection = selection
        self.bounds = bounds
        self.components = components
        self.timeZone = timeZone
    }

    var body: some View {
        Group {
            if let timeZone { picker.environment(\.timeZone, timeZone) }
            else { picker }
        }
    }

    @ViewBuilder private var picker: some View {
        if let bounds {
            DatePicker(title, selection: $selection, in: bounds, displayedComponents: components).labelsHidden()
        } else {
            DatePicker(title, selection: $selection, displayedComponents: components).labelsHidden()
        }
    }
}

/// Renders display names and caller-owned actions. It never opens a file panel.
struct LauncherFormFileSelection<Actions: View>: View {
    let names: [String]
    var placeholder = "未选择文件"
    var summaryLineLimit = 1
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        let summary = names.isEmpty ? placeholder : names.joined(separator: "、")
        HStack(spacing: 8) {
            Text(verbatim: summary).foregroundStyle(.secondary).lineLimit(summaryLineLimit)
                .truncationMode(.middle).help(summary)
            Spacer(minLength: 4)
            actions().fixedSize(horizontal: true, vertical: false)
        }
    }
}

struct LauncherFormAccessoryLink: View {
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View { Button(title, action: action).buttonStyle(.link) }
}

/// Native editor behavior is shared. The form chooses height and owns focus.
struct LauncherFormTextArea: View {
    @Binding var text: String
    private let selection: Binding<TextSelection?>?
    private let placeholder: String

    init(text: Binding<String>, selection: Binding<TextSelection?>? = nil, placeholder: String = "") {
        _text = text
        self.selection = selection
        self.placeholder = placeholder
    }

    var body: some View {
        Group {
            if let selection { TextEditor(text: $text, selection: selection) }
            else { TextEditor(text: $text) }
        }
        .scrollContentBackground(.hidden)
        .overlay(alignment: .topLeading) {
            if text.isEmpty, !placeholder.isEmpty {
                Text(placeholder)
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 5)
                    .padding(.top, 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

struct LauncherFormCheckbox: View {
    let title: String
    @Binding var isOn: Bool
    let showsLabel: Bool

    init(_ title: String, isOn: Binding<Bool>, showsLabel: Bool = true) {
        self.title = title
        _isOn = isOn
        self.showsLabel = showsLabel
    }

    var body: some View {
        let toggle = Toggle(title, isOn: $isOn).toggleStyle(.checkbox)
        if showsLabel { toggle } else { toggle.labelsHidden() }
    }
}

struct LauncherFormSeparator: View {
    var body: some View {
        Divider()
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 8)
            .mask {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.14),
                    .init(color: .black, location: 0.86),
                    .init(color: .clear, location: 1)
                ], startPoint: .leading, endPoint: .trailing)
            }
            .accessibilityHidden(true)
    }
}

/// Form trigger and floating menu shared by single and multiple selection.
struct LauncherFormChoicePicker: View {
    let id: String
    let label: String
    let displayTitle: String
    let options: [ResultFilterOption]
    let selectedIDs: Set<String>
    @Binding var open: Bool
    var keepsOpen = false
    var displayIcon: AnyView? = nil
    var triggerSymbol: String? = nil
    var searchPlaceholder = "搜索…"
    var optionsForQuery: ((String) -> [ResultFilterOption])? = nil
    var keepsTriggerVisible = true
    var preferredMenuWidth: CGFloat? = nil
    var fieldFocus: FocusState<String?>.Binding? = nil
    var focusID: String? = nil
    let choose: (String) -> Void
    @FocusState private var triggerFocused: Bool

    @ViewBuilder private var focusedTrigger: some View {
        if let fieldFocus, let focusID {
            trigger.focusable(interactions: .edit)
                .focused(fieldFocus, equals: focusID)
                .onKeyPress(.space) { toggle(); return .handled }
                .onKeyPress(.downArrow) {
                    guard !open else { return .ignored }
                    toggle()
                    return .handled
                }
        } else {
            trigger.focusable(interactions: .edit).focused($triggerFocused)
                .onKeyPress(.space) { toggle(); return .handled }
                .onKeyPress(.downArrow) {
                    guard !open else { return .ignored }
                    toggle()
                    return .handled
                }
        }
    }

    private var trigger: some View {
        Button(action: toggle) {
            LauncherCreationControl(focused: open || (fieldFocus.map { $0.wrappedValue == focusID } ?? triggerFocused)) {
                HStack {
                    if let displayIcon { displayIcon }
                    if !displayTitle.isEmpty { Text(displayTitle).lineLimit(1) }
                    Spacer()
                    Image(systemName: triggerSymbol ?? (open ? "chevron.up" : "chevron.down"))
                        .font(.system(size: triggerSymbol == nil ? 10 : 14, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(displayTitle)
    }

    var body: some View {
        focusedTrigger.anchorPreference(key: CreationPickerMenuPreference.self, value: .bounds) { anchor in
            guard open else { return nil }
            return CreationPickerMenu(id: id, anchor: anchor, preferredWidth: preferredMenuWidth,
                                      keepsTriggerVisible: keepsTriggerVisible, dismiss: dismiss) { width, rows in
                AnyView(CreationPickerOptions(options: options, selectedIDs: selectedIDs,
                    width: width, rows: rows, keepsOpen: keepsOpen, searchPlaceholder: searchPlaceholder,
                    optionsForQuery: optionsForQuery, choose: { option in
                        choose(option.id)
                        if !keepsOpen { dismiss() }
                    }, dismiss: dismiss))
            }
        }
    }

    private func toggle() {
        if open { dismiss(); return }
        if let fieldFocus, fieldFocus.wrappedValue == focusID { fieldFocus.wrappedValue = nil }
        triggerFocused = false
        open = true
    }

    private func dismiss() {
        open = false
        if let fieldFocus, let focusID { fieldFocus.wrappedValue = focusID }
        else { triggerFocused = true }
    }
}

/// The same field is used by command forms opened from search and the store.
struct LauncherCommandArgumentChoiceField: View {
    let target: LauncherAction.ArgumentForm
    @Binding var selection: String
    @Binding var open: Bool

    var body: some View {
        let label = target.singleValueLabel ?? "启动参数"
        LauncherCreationField(label) {
            LauncherCreationPicker(label: label, selection: $selection, values: target.choices.map(\.value), open: $open,
                                   choiceID: { $0 }, title: { value in target.choices.first { $0.value == value }?.title ?? value },
                                   searchValue: { $0 })
        }
    }
}

/// Adapter for existing fixed, typed choices.
struct LauncherCreationPicker<Value: Hashable>: View {
    let label: String
    @Binding var selection: Value
    let values: [Value]
    @Binding var open: Bool
    let choiceID: (Value) -> String
    let title: (Value) -> String
    var searchValue: ((Value) -> String)? = nil

    var body: some View {
        let choices = stableChoices()
        let options = choices.map { choice in
            ResultFilterOption(id: choice.id, title: title(choice.value), symbol: "",
                               keywords: searchValue.map { [$0(choice.value)] } ?? [], searchID: "")
        }
        let selected = choices.first { $0.value == selection }.map { Set([$0.id]) } ?? []
        LauncherFormChoicePicker(id: label, label: label, displayTitle: title(selection),
            options: options, selectedIDs: selected, open: $open, keepsTriggerVisible: false) { id in
                guard let choice = choices.first(where: { $0.id == id }) else { return }
                selection = choice.value
            }
    }

    private func stableChoices() -> [(id: String, value: Value)] {
        var seen = Set<String>()
        return values.compactMap { value in
            let key = choiceID(value)
            return seen.insert(key).inserted ? (key, value) : nil
        }
    }
}

private struct CreationPickerOptions: View {
    let options: [ResultFilterOption]
    let selectedIDs: Set<String>
    let width: CGFloat
    let rows: Int
    let keepsOpen: Bool
    let searchPlaceholder: String
    let optionsForQuery: ((String) -> [ResultFilterOption])?
    let choose: (ResultFilterOption) -> Void
    let dismiss: () -> Void
    @State private var query = ""

    var body: some View {
        let firstSelected = options.first { selectedIDs.contains($0.id) }?.id ?? ""
        ResultFilterPanel(selection: firstSelected,
                          options: optionsForQuery?(query) ?? ResultFilterPanel.matches(options, query: query),
                          query: $query, searchPlaceholder: searchPlaceholder, emptyTitle: "没有匹配选项",
                          width: width, maximumVisibleRows: rows, checkedIDs: selectedIDs,
                          preservesHighlightOnChoose: keepsOpen,
                          choose: choose, dismiss: dismiss)
        .onKeyPress(.escape) {
            guard !SearchField.isComposing else { return .ignored }
            dismiss()
            return .handled
        }
    }
}

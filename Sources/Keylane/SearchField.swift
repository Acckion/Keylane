import AppKit
import SwiftUI

struct SearchFieldSelectionRequest {
    let id = UUID()
    let query: String

    func selection(for current: String, focused: Bool, composing: Bool) -> TextSelection? {
        guard focused, !composing, !current.isEmpty, current.utf16.elementsEqual(query.utf16) else { return nil }
        return TextSelection(range: current.startIndex..<current.endIndex)
    }
}

/// Standard SwiftUI text input owns the field editor and IME lifecycle.
/// Never copy model text into an active NSTextField or select its text on every render.
struct SearchField: View {
    @Binding var text: String
    let placeholder: String
    var focusToken: Int
    var wantsFocus: Bool = true
    var compact = false
    var navigation: String = "arrows"
    let submit: () -> Void
    let move: (Int) -> Void
    let escape: () -> Void
    var back: (() -> Void)? = nil
    var forward: (() -> Void)? = nil
    var navigateWhileTyping = false
    var spaceAtEnd: ((String) -> Bool)? = nil
    var rightAtEnd: ((String) -> Bool)? = nil
    var caretAtEndOnFocus = false
    var insertEmoji: ((NSRange) -> Bool)? = nil
    var tab: ((String) -> Bool)? = nil
    var selectionRequest: SearchFieldSelectionRequest? = nil
    @State private var tabMonitor: Any?
    @State private var appliedSelectionToken: UUID?
    @State private var selection: TextSelection?
    @FocusState private var focused: Bool
    var body: some View {
        TextField(placeholder, text: $text, selection: $selection)
            .textFieldStyle(.plain)
            .font(.system(size: compact ? 14 : 19))
            // The native editor draws the standard-size line one point higher while focused.
            .offset(y: focused && !compact ? 1 : 0)
            .animation(nil, value: focused)
            .focused($focused)
            .accessibilityLabel(placeholder)
            .onSubmit { if !Self.isComposing { submit() } }
            .onKeyPress(keys: [.space]) { press in
                guard let enter = spaceAtEnd, press.modifiers.isEmpty, !Self.isComposing,
                      let editor = NSApp.keyWindow?.firstResponder as? NSTextView,
                      editor.string == text, editor.selectedRange() == NSRange(location: text.utf16.count, length: 0)
                else { return .ignored }
                return enter(text) ? .handled : .ignored
            }
            .onKeyPress(phases: .down) { press in
                guard let insertEmoji, press.characters == ":", !Self.isComposing,
                      press.modifiers.intersection([.command, .option, .control]).isEmpty,
                      let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.string == text,
                      let range = Range(editor.selectedRange(), in: text),
                      range.lowerBound == text.startIndex || text[text.index(before: range.lowerBound)].isWhitespace
                else { return .ignored }
                return insertEmoji(editor.selectedRange()) ? .handled : .ignored
            }
            .onKeyPress(keys: [.leftArrow], phases: [.down, .repeat]) { guard (text.isEmpty || (navigateWhileTyping && $0.modifiers == .option)), !Self.isComposing, let back else { return .ignored }; back(); return .handled }
            .onKeyPress(keys: [.rightArrow], phases: [.down, .repeat]) { guard (text.isEmpty || (navigateWhileTyping && $0.modifiers == .option)), !Self.isComposing, let forward else { return .ignored }; forward(); return .handled }
            .onKeyPress(.downArrow) { guard !Self.isComposing else { return .ignored }; move(1); return .handled }
            .onKeyPress(.upArrow) { guard !Self.isComposing else { return .ignored }; move(-1); return .handled }
            .onKeyPress(phases: .down) { press in
                guard !Self.isComposing, press.modifiers == .control else { return .ignored }
                let down = navigation == "vim" ? "j" : navigation == "emacs" ? "n" : ""
                let up = navigation == "vim" ? "k" : navigation == "emacs" ? "p" : ""
                if !down.isEmpty && press.characters == down { move(1); return .handled }
                if !up.isEmpty && press.characters == up { move(-1); return .handled }
                if navigation == "vim" {
                    if press.characters == "h", let back { back(); return .handled }
                    if press.characters == "l", let forward { forward(); return .handled }
                }
                return .ignored
            }
            .onExitCommand { if !Self.isComposing { escape() } }
            .onAppear { updateTabMonitor() }
            .onChange(of: "\(focusToken):\(wantsFocus):\(tab != nil):\(rightAtEnd != nil)") { _, _ in
                updateTabMonitor()
            }
            .onDisappear {
                if let tabMonitor { NSEvent.removeMonitor(tabMonitor) }
                tabMonitor = nil
            }
            .task(id: "\(focusToken):\(wantsFocus):\(selectionRequest?.id.uuidString ?? "")") {
                await Task.yield()
                guard !Task.isCancelled else { return }
                let composing = selectionRequest != nil && Self.isComposing
                focused = wantsFocus
                if wantsFocus && caretAtEndOnFocus {
                    await Task.yield()
                    guard !Task.isCancelled, focused, !Self.isComposing else { return }
                    selection = TextSelection(insertionPoint: text.endIndex)
                    return
                }
                guard let selectionRequest, appliedSelectionToken != selectionRequest.id else { return }
                appliedSelectionToken = selectionRequest.id
                guard wantsFocus else { return }
                // Only the binding owned by this field can change its selection.
                await Task.yield()
                guard !Task.isCancelled,
                      let range = selectionRequest.selection(for: text, focused: focused,
                                                             composing: composing || Self.isComposing) else { return }
                selection = range
            }
    }
    private func updateTabMonitor() {
        if let tabMonitor { NSEvent.removeMonitor(tabMonitor) }
        tabMonitor = nil
        guard tab != nil, wantsFocus else { return }
        tabMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard (event.keyCode == 48 || event.keyCode == 124), focused, wantsFocus, let tab,
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  let window = NSApp.keyWindow, window.isKeyWindow,
                  event.window == nil || event.window === window,
                  let editor = window.firstResponder as? NSTextView, !editor.hasMarkedText(),
                  editor.string == text else { return event }
            if event.keyCode == 124 {
                guard let rightAtEnd, !event.isARepeat,
                      editor.selectedRange() == NSRange(location: text.utf16.count, length: 0) else { return event }
                return rightAtEnd(editor.string) ? nil : event
            }
            if event.isARepeat { return nil }
            return tab(editor.string) ? nil : event
        }
    }

    static var isComposing: Bool { (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() ?? false }
}
extension Notification.Name {
    static let launcherShown = Notification.Name("Keylane.launcherShown")
    static let launcherHidden = Notification.Name("Keylane.launcherHidden")
    static let launcherClearSavedSearch = Notification.Name("Keylane.launcherClearSavedSearch")
    static let launcherResetSearch = Notification.Name("Keylane.launcherResetSearch")
}

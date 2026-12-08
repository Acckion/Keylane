import SwiftUI
import AppKit
import KeylaneCore

struct ShortcutRecorder: View {
    enum Presentation {
        case popover, inline, launcherMenu
    }

    enum Appearance { case standard, hoverOnly }

    struct LauncherMenu {
        var save: (Shortcut?) throws -> Void
        var back: () -> Void

        func cancel(cleanup: () -> Void) {
            close(cleanup: cleanup)
            back()
        }

        // A dismissed launcher is not a confirmation, even with a locked
        // candidate or a second-step conflict confirmation on screen.
        func close(cleanup: () -> Void) { cleanup() }

        static func handleKeyDown(_ event: NSEvent, hasModifiers: Bool,
                                  cancel: () -> Void, confirm: () -> Void,
                                  clear: () -> Void, record: () -> Void) -> NSEvent? {
            switch LauncherShortcutRecordingKey(key: event.keyCode, hasModifiers: hasModifiers, isRepeat: event.isARepeat) {
            case .cancel: cancel()
            case .confirm: confirm()
            case .clear: clear()
            case .record: record()
            case .consumeRepeat: break
            }
            return nil // Do not deliver recording key-downs to Launcher actions.
        }

        func submit(_ draft: Shortcut?, prepare: () -> Void, finish: () -> Void, failed: (Error) -> Void) {
            prepare()
            do { try save(draft) }
            catch { failed(error); return }
            finish()
            back()
        }
    }

    let shortcut: Shortcut?
    var title = "快捷键"
    var icon: () -> AnyView = { AnyView(Image(systemName: "keyboard")) }
    var presentation: Presentation = .popover
    var appearance: Appearance = .standard
    var launcherMenu: LauncherMenu? = nil
    var changed: (Shortcut?) -> Void = { _ in }
    @State private var saveError: String?
    @StateObject private var map = ShortcutMapController()
    @State private var confirming: [ShortcutMapEntry]?
    @State private var checking = false
    @State private var recording = false
    @State private var popoverVisible = false
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @State private var monitor: Any?
    @State private var resignObserver: NSObjectProtocol?
    @State private var capture = ShortcutRecordingInput()
    @State private var pendingSingle: Task<Void, Never>?
    @State private var conflictTarget: NSRunningApplication?
    private var draft: Shortcut? { capture.draft }
    var body: some View {
        Group {
            switch presentation {
            case .popover:
                recorderButton.popover(isPresented: popoverPresentation, arrowEdge: .bottom) {
                    recordingPanel.background(ShortcutRecorderClickBoundary(onOutside: confirmOutsideClick))
                }
            case .inline:
                VStack(alignment: .leading, spacing: 8) {
                    recorderButton
                    if recording {
                        recordingPanel.background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .launcherHidden)) { _ in finish() }
            case .launcherMenu:
                recordingPanel
                    .task { start() }
                    .onReceive(NotificationCenter.default.publisher(for: .launcherHidden)) { _ in closeRecording() }
            }
        }
        .onChange(of: draft) { _, _ in confirming = nil; saveError = nil }
        .onChange(of: conflictCandidate) { _, candidate in
            guard recording, !checking else { return }
            if candidate == nil { map.stop() }
            else { map.load(conflictTarget) }
        }
        .onChange(of: recording) { _, active in if !active { finish() } }
        .onDisappear { closeRecording() }
    }

    private var popoverPresentation: Binding<Bool> {
        Binding(get: { popoverVisible }, set: { visible in
            popoverVisible = visible
            if !visible && recording { _ = confirmOutsideClick() }
        })
    }

    private var showsClearButton: Bool {
        shortcut != nil && !recording && (appearance == .standard || hovering && isEnabled)
    }

    private var recorderButton: some View {
        HStack(spacing: 4) {
            Button { start() } label: {
                recorderLabel.font(.system(size: 12))
                    .frame(minHeight: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .accessibilityLabel(title)
            .accessibilityActions {
                if shortcut != nil && !recording && !showsClearButton && isEnabled {
                    Button("清除快捷键") { changed(nil) }
                }
            }
            .help("录制快捷键")

            if showsClearButton {
                SettingsIconButton("清除快捷键", symbol: "xmark", compact: true) { changed(nil) }
                    .fixedSize()
            } else if shortcut != nil && appearance == .hoverOnly {
                // Keep the hover target and the keycap width stable when the clear action appears.
                Color.clear.frame(width: 22, height: 22).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 7)
        .background(.primary.opacity((hovering && isEnabled) || recording ? 0.13 : appearance == .standard ? 0.08 : 0),
                    in: RoundedRectangle(cornerRadius: 8))
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onHover { hovering = $0 }
    }

    @ViewBuilder private var recorderLabel: some View {
        if let shortcut {
            if appearance == .hoverOnly {
                ViewThatFits(in: .horizontal) {
                    Keycaps(keys: shortcut.keycaps)
                    Keycaps(keys: shortcut.keycaps, maximumPerRow: 5)
                }
            } else {
                Keycaps(keys: shortcut.keycaps)
            }
        } else {
            Text("添加快捷键")
                .foregroundStyle(Color(nsColor: .placeholderTextColor))
        }
    }

    private var conflictCandidate: Shortcut? {
        guard capture.phase == .locked, draft != shortcut, let draft, draft.isValid, draft.gesture == nil, !draft.usesFn else { return nil }
        return draft
    }

    private var hasChange: Bool { capture.phase == .locked && draft != shortcut }

    private var recordingPanel: some View {
        VStack(spacing: 0) {
            if presentation == .launcherMenu {
                ScrollView {
                    recordingContent
                    if let saveError {
                        Text(saveError).font(.caption).foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16).padding(.bottom, 8)
                            .accessibilityAddTraits(.updatesFrequently)
                    }
                }
                .defaultScrollAnchor(.center, for: .alignment)
            } else {
                recordingContent
            }
            Divider()
            HStack(spacing: 8) {
                icon().frame(width: 20, height: 20).accessibilityHidden(true)
                Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Spacer(minLength: 8)
                if presentation == .launcherMenu {
                    Button("返回", action: cancelLauncherEditor).buttonStyle(.plain)
                    Keycap(text: "Esc")
                    Button(checking ? "检查中…" : confirming != nil ? "仍然绑定" : "保存", action: confirmOrClose)
                        .buttonStyle(.plain)
                        .disabled(checking || (capture.phase == .capturing && capture.singleDeadline == nil)
                                  || (capture.phase == .locked && draft?.isValid == false))
                    Keycap(text: "↩")
                } else {
                    Button(checking ? "检查中…" : confirming != nil ? "仍然绑定" : "关闭", action: confirmOrClose)
                        .buttonStyle(.plain).disabled(checking || capture.phase == .locked && draft?.isValid == false)
                    Keycap(text: "Esc")
                    if capture.phase != .capturing || capture.singleDeadline != nil {
                        Text("或").font(.caption).foregroundStyle(.secondary)
                        Keycap(text: "↩")
                    }
                }
            }.padding(14)
        }
        .frame(width: presentation == .launcherMenu ? LauncherActionListPanel.width : 350)
    }

    @ViewBuilder private var recordingContent: some View {
        switch capture.phase {
        case .idle:
            ShortcutRecorderExamples()
        case .capturing:
            Keycaps(keys: capture.liveKeycaps)
                .scaleEffect(1.2)
                .frame(maxWidth: .infinity, minHeight: ShortcutRecorderExamples.contentHeight)
        case .locked:
            lockedKeys
        }
    }

    private var lockedKeys: some View {
        VStack(spacing: 9) {
            if let draft {
                Text("按 ⌫ 删除").font(.callout).foregroundStyle(.secondary)
                editableKeycaps(draft)
                    .scaleEffect(1.2)
                    .frame(height: 28)
                    .contextMenu { recordingOptions }
                if ShortcutModifierFamily.allCases.contains(where: draft.canCycleSide) {
                    HStack(spacing: 4) {
                        Text("点击键帽切换左、右或通用")
                        Image(systemName: "info.circle")
                            .help("通用可用任一侧触发；双击的两枚键帽一起切换。同一修饰键左右同时按时，侧别固定。")
                            .accessibilityLabel("通用可用任一侧触发，左右同按的侧别固定")
                    }.font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("或按下其他快捷键替换").font(.callout).foregroundStyle(.secondary)
                }
                if !draft.isValid {
                    Text("请选择受支持的快捷键。").font(.caption).foregroundStyle(.orange)
                }
                if let candidate = conflictCandidate {
                    ForEach(map.overlaps(candidate)) { item in
                        Text("\(item.source == .system ? "系统占用" : "应用快捷键重叠")：\(item.title)")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                if confirming != nil {
                    Text(presentation == .launcherMenu ? "再按一次 Enter 以确认绑定。" : "再按一次 Esc 或 Enter 以确认绑定。").font(.caption).foregroundStyle(.orange)
                }
            } else {
                Text("已清除快捷键").font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: ShortcutRecorderExamples.contentHeight)
        .padding(.horizontal, 24)
    }

    private func editableKeycaps(_ shortcut: Shortcut) -> some View {
        HStack(spacing: 3) {
            ForEach(Array(shortcut.keycaps.enumerated()), id: \.offset) { _, cap in
                if let last = cap.last,
                   let family = ShortcutModifierFamily.allCases.first(where: { $0.symbol == String(last) }),
                   shortcut.canCycleSide(of: family) {
                    Button {
                        capture.replace(shortcut.cyclingSide(of: family))
                    } label: {
                        Keycap(text: cap)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(cap)，切换左右侧别")
                } else {
                    Keycap(text: cap)
                }
            }
        }
    }

    @ViewBuilder private var recordingOptions: some View {
        if let draft, draft.gesture == nil {
            Menu("调整修饰键") {
                ForEach([UInt32(4096), 2048, 512, 256], id: \.self) { mask in
                    Button {
                        var replacement = draft
                        replacement.modifiers ^= mask
                        capture.replace(replacement)
                    } label: {
                        let name = mask == 4096 ? "Control" : mask == 2048 ? "Option" : mask == 512 ? "Shift" : "Command"
                        if draft.modifiers & mask != 0 { Label(name, systemImage: "checkmark") }
                        else { Text(name) }
                    }
                }
            }
        }
        Menu("选择修饰键手势") {
            ForEach(ModifierShortcutGesture.presets, id: \.self) { gesture in
                Button(gesture.title) {
                    capture.replace(Shortcut(gesture: gesture))
                }
            }
        }
    }

    private func start() {
        guard !recording else { return }
        capture = ShortcutRecordingInput(existing: shortcut)
        confirming = nil
        saveError = nil
        conflictTarget = ShortcutMapController.previousApplication
        (NSApp.delegate as? Delegate)?.shortcuts.suspend(); recording = true
        if presentation == .popover { popoverVisible = true }
        resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.willResignActiveNotification,
                                                                 object: NSApp, queue: .main) { _ in
            if presentation == .popover { _ = confirmOutsideClick() }
            else { closeRecording() }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { event in
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let physicalFn = capture.held.contains(.fn) || CGEventSource.keyState(.hidSystemState, key: PhysicalModifier.fn.rawValue)
            if event.type == .flagsChanged {
                capture.modifiersChanged(ModifierGestureMonitor.physicalModifiers(in: event), time: event.timestamp)
                scheduleSingleLock()
                return event
            }
            if event.type == .keyUp { capture.ordinaryKeyUp(UInt32(event.keyCode)); return event }
            let record = {
                pendingSingle?.cancel()
                capture.ordinaryKeyDown(Shortcut(event: event, physicalFn: physicalFn))
            }
            if presentation == .launcherMenu {
                return LauncherMenu.handleKeyDown(event, hasModifiers: !modifiers.isEmpty || physicalFn,
                                                  cancel: cancelLauncherEditor, confirm: confirmOrClose,
                                                  clear: clearRecording, record: record)
            }
            if event.isARepeat { return nil }
            if modifiers.isEmpty && !physicalFn {
                if event.keyCode == 53 || event.keyCode == 36 { confirmOrClose(); return nil }
                if event.keyCode == 51 || event.keyCode == 117 { clearRecording(); return nil }
            }
            record()
            return nil
        }
    }

    private func clearRecording() {
        pendingSingle?.cancel()
        capture.replace(nil)
    }

    private func scheduleSingleLock() {
        pendingSingle?.cancel()
        guard let deadline = capture.singleDeadline else { return }
        pendingSingle = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(max(0, deadline - ProcessInfo.processInfo.systemUptime))) }
            catch { return }
            guard !Task.isCancelled, recording, capture.singleDeadline == deadline else { return }
            capture.advance(time: deadline)
        }
    }

    private func confirmOrClose() {
        guard presentation != .launcherMenu || !checking else { return }
        pendingSingle?.cancel()
        capture.completePendingSingle()
        if capture.phase == .capturing {
            if presentation != .launcherMenu { finish() }
        } else { commitDraft() }
    }

    /// Return whether to consume the click while a candidate is still being
    /// checked, so AppKit cannot dismiss the popover before the decision.
    private func confirmOutsideClick() -> Bool {
        guard recording else { return false }
        guard !checking else { return true }
        pendingSingle?.cancel()
        capture.completePendingSingle()
        guard capture.phase == .locked, draft?.isValid != false else { finish(); return false }
        commitDraft(allowConflictOverride: false)
        return recording
    }

    private func commitDraft(allowConflictOverride: Bool = true) {
        guard !checking else { return }
        guard hasChange else {
            if presentation == .launcherMenu { cancelLauncherEditor() }
            else { finish() }
            return
        }
        guard let value = draft else { saveDraft(nil); return }
        guard value.isValid else { return }
        if value.gesture != nil || value.usesFn { saveDraft(value); return }
        checking = true
        map.load(conflictTarget) {
            checking = false
            guard recording, capture.phase == .locked, draft == value else {
                confirming = nil
                if presentation == .popover && !popoverVisible { finish() }
                return
            }
            let evidence = map.overlaps(value)
            if !evidence.isEmpty && (!allowConflictOverride || confirming != evidence) {
                confirming = evidence
                if presentation == .popover && !popoverVisible {
                    if NSApp.isActive { popoverVisible = true }
                    else {
                        finish()
                        (NSApp.delegate as? Delegate)?.model.error = "快捷键有冲突，未保存。请重新打开录入框确认。"
                    }
                }
                return
            }
            saveDraft(value)
        }
    }

    private func closeRecording() {
        if let launcherMenu { launcherMenu.close { finish() } }
        else { finish() }
    }

    private func cancelLauncherEditor() {
        launcherMenu?.cancel { finish() }
    }

    private func saveDraft(_ value: Shortcut?) {
        guard let launcherMenu else {
            finish()
            changed(value)
            return
        }
        // Re-enable registration synchronously before attempting the write.
        // apply() only stages specs while suspended, so saving before this
        // point could persist a key whose registration actually fails.
        let manager = (NSApp.delegate as? Delegate)?.shortcuts
        launcherMenu.submit(value, prepare: {
            do { try manager?.resume() }
            catch { (NSApp.delegate as? Delegate)?.model.error = error.localizedDescription }
        }, finish: {
            finish(resumeShortcuts: false)
        }, failed: { error in
            manager?.suspend()
            saveError = error.localizedDescription
            confirming = nil
        })
    }

    private func finish(resumeShortcuts: Bool = true) {
        guard recording || monitor != nil || resignObserver != nil else { return }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        map.stop()
        conflictTarget = nil
        checking = false; confirming = nil
        pendingSingle?.cancel(); pendingSingle = nil
        capture = ShortcutRecordingInput()
        if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil
        recording = false
        popoverVisible = false
        if resumeShortcuts {
            do { try (NSApp.delegate as? Delegate)?.shortcuts.resume() }
            catch { (NSApp.delegate as? Delegate)?.model.error = error.localizedDescription }
        }
    }
}

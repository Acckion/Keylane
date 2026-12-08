import SwiftUI
import AppKit
import KeylaneCore

struct ShortcutRecorder: View {
    enum Presentation {
        case popover, inline, launcherMenu
    }

    let shortcut: Shortcut?
    var title = "快捷键"
    var icon: () -> AnyView = { AnyView(Image(systemName: "keyboard")) }
    var presentation: Presentation = .popover
    var onCancel: (() -> Void)? = nil
    let changed: (Shortcut?) -> Void
    @StateObject private var map = ShortcutMapController()
    @State private var confirming: [ShortcutMapEntry]?
    @State private var checking = false
    @State private var recording = false
    @State private var hovering = false
    @State private var monitor: Any?
    @State private var resignObserver: NSObjectProtocol?
    @State private var draft: Shortcut?
    @State private var liveModifiers: [String] = []
    @State private var keyHeld = false
    var body: some View {
        Group {
            switch presentation {
            case .popover:
                recorderButton.popover(isPresented: $recording, arrowEdge: .bottom) {
                    recordingPanel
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
                    .onReceive(NotificationCenter.default.publisher(for: .launcherHidden)) { _ in finish() }
            }
        }
        .onChange(of: draft) { _, _ in confirming = nil }
        .onChange(of: recording) { _, active in if !active { finish() } }
        .onDisappear { finish() }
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
            .help("录制快捷键，Escape 取消")

            if shortcut != nil && !recording {
                SettingsIconButton("清除快捷键", symbol: "xmark", compact: true) { changed(nil) }
            }
        }
        .padding(.horizontal, 7)
        .background(.primary.opacity(hovering || recording ? 0.13 : 0.08), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onHover { hovering = $0 }
    }
    @ViewBuilder private var recorderLabel: some View {
        if let shortcut { Keycaps(keys: shortcut.keycaps) }
        else { Text("添加快捷键") }
    }

    private var recordingPanel: some View {
        VStack(spacing: 0) {
            if presentation == .launcherMenu {
                ScrollView { recordingControls }
                    .defaultScrollAnchor(.center, for: .alignment)
            } else {
                recordingControls
            }
            Divider()
            HStack {
                icon().frame(width: 20, height: 20).accessibilityHidden(true)
                Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Spacer()
                Button(presentation == .launcherMenu ? "返回" : "取消", action: cancel).buttonStyle(.plain)
                Keycap(text: "Esc")
                Button(checking ? "检查中…" : confirming == nil ? "完成" : "仍然绑定", action: commitDraft).buttonStyle(.plain).disabled(checking)
                Keycap(text: "↩")
            }.padding(16)
        }
        .frame(width: presentation == .launcherMenu ? LauncherActionListPanel.width : 350)
    }

    private var recordingControls: some View {
        VStack(spacing: 18) {
            Text(draft == nil ? "按下要设置的快捷键" : "按 ⌫ 删除，或输入新的快捷键")
                .font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary)
            if !liveModifiers.isEmpty && draft == nil {
                Keycaps(keys: liveModifiers).padding(10)
                    .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            }
            if let draft {
                Keycaps(keys: liveModifiers.isEmpty ? draft.keycaps : liveModifiers).padding(10)
                    .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    .help("直接按键可重新录制；下方可调整修饰键")
                HStack(spacing: 8) {
                    ForEach([UInt32(4096), 2048, 512, 256], id: \.self) { mask in
                        Button {
                            self.draft?.modifiers ^= mask
                        } label: {
                            Text(mask == 4096 ? "⌃" : mask == 2048 ? "⌥" : mask == 512 ? "⇧" : "⌘")
                                .foregroundStyle(draft.modifiers & mask != 0 ? Color.primary : Color.secondary)
                        }.buttonStyle(ContentActionButtonStyle())
                    }
                }
            } else if liveModifiers.isEmpty {
                Text("等待输入…").font(.title3).foregroundStyle(.tertiary).frame(height: 48)
            }
            Text("点击修饰键可继续调整").font(.caption).foregroundStyle(.secondary)
            if let draft {
                ForEach(map.overlaps(draft)) { item in
                    Text("\(item.source == .system ? "系统占用" : "应用快捷键重叠")：\(item.title)")
                        .font(.caption).foregroundStyle(.orange)
                }
                Text(map.loading ? "正在读取快捷键…" : map.overlaps(draft).isEmpty ? "未发现已知外部冲突" : "继续绑定可能影响上述操作")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(map.coverage).font(.caption).foregroundStyle(.secondary)
            if confirming != nil {
                Text("再次点击“仍然绑定”以确认。").font(.caption).foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(presentation == .launcherMenu ? 18 : 28)
    }

    private func cancel() {
        finish()
        onCancel?()
    }

    private func start() {
        guard !recording else { return }
        draft = shortcut
        confirming = nil
        map.load(ShortcutMapController.previousApplication)
        liveModifiers = []; keyHeld = false
        (NSApp.delegate as? Delegate)?.shortcuts.suspend(); recording = true
        resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.willResignActiveNotification,
                                                                 object: NSApp, queue: .main) { _ in cancel() }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { event in
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.type == .flagsChanged {
                if !keyHeld {
                    liveModifiers = [(NSEvent.ModifierFlags.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
                        .compactMap { modifiers.contains($0.0) ? $0.1 : nil }
                }
                return event
            }
            if event.type == .keyUp { keyHeld = false; return event }
            keyHeld = true
            liveModifiers = []
            if modifiers.isEmpty {
                if event.keyCode == 53 { cancel(); return nil }
                if event.keyCode == 36 { commitDraft(); return nil }
                if event.keyCode == 51 || event.keyCode == 117 { draft = nil; return nil }
            }
            draft = Shortcut(event: event)
            return nil
        }
    }
    private func commitDraft() {
        guard !checking else { return }
        guard let value = draft else { finish(); changed(nil); return }
        checking = true
        map.load(map.target) {
            checking = false
            guard recording, draft == value else { confirming = nil; return }
            let evidence = map.overlaps(value)
            if !evidence.isEmpty && confirming != evidence { confirming = evidence; return }
            finish()
            changed(value)
        }
    }

    private func finish() {
        guard recording || monitor != nil || resignObserver != nil else { return }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        map.stop()
        checking = false; confirming = nil
        draft = nil
        liveModifiers = []; keyHeld = false
        if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil
        recording = false
        do { try (NSApp.delegate as? Delegate)?.shortcuts.resume() }
        catch { (NSApp.delegate as? Delegate)?.model.error = error.localizedDescription }
    }
}

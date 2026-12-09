import AppKit
import Combine
import KeylaneCore

/// A cached native menu, not a persistent guest. Refresh and click each use one
/// bounded admission. A click is accepted only if the rebuilt menu agrees.
@MainActor
final class MacOSExtensionMenuBarCommand {
    typealias Menu = MacOSReviewedViewSession.Menu
    private let installation: RaycastStoreInstallation
    private let command: RaycastExtensionManifest.Command
    private let backend: RaycastStoreInstallCoordinator
    private weak var delegate: Delegate?
    private var job: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var queued: (action: String, menu: Menu, rightClick: Bool)?
    private var active = false
    private var sleeping = false
    private var snapshot: Menu?
    private var observers: Set<AnyCancellable> = []

    init(installation: RaycastStoreInstallation, command: RaycastExtensionManifest.Command,
         backend: RaycastStoreInstallCoordinator, delegate: Delegate) {
        self.installation = installation; self.command = command
        self.backend = backend; self.delegate = delegate
    }

    private var id: String { "store-menu:" + command.id }
    private var owner: String { id + ":" + installation.id.uuidString }

    func restore() {
        guard MacOSReviewedMenuActivation.shouldRestore(command.id, installationEnabled: installation.enabled,
                                                        preferences: .standard) else { return }
        activate(input: .init(type: .background))
    }

    func activate(input: MacOSReviewedCommandLifecycle.Input = .init()) {
        guard let delegate else { return }
        if input.type == .userInitiated {
            MacOSReviewedMenuActivation.remember(command.id, preferences: .standard)
        }
        if !active {
            active = true
            delegate.model.menuBar.register(id: id, owner: owner, title: command.title, defaultVisible: true,
                presentation: .init(toolTip: command.title, isVisible: false), commands: { [weak self] in
                    self?.commands(self?.snapshot?.items ?? []) ?? []
                })
            delegate.model.menuBar.observeOpening(id: id) { [weak self] in
                self?.fetch(input: .init(type: .background))
            }
            delegate.model.menuBar.observeEnabled(id: id) { [weak self] enabled in
                if enabled { Task { @MainActor [weak self] in self?.resume() } } else { self?.suspend() }
            }
            let notifications = NSWorkspace.shared.notificationCenter
            notifications.publisher(for: NSWorkspace.willSleepNotification).receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.sleeping = true; self?.suspend() }.store(in: &observers)
            notifications.publisher(for: NSWorkspace.didWakeNotification).receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.sleeping = false; self?.resume() }.store(in: &observers)
            delegate.model.launcherModules?.availabilityChanges.sink { [weak self] _ in
                guard let self else { return }
                if self.isCurrent { self.resume() } else { self.suspend(); self.publish(nil) }
            }.store(in: &observers)
        }
        if input.type == .userInitiated, !delegate.model.menuBar.isEnabled(id) {
            delegate.model.menuBar.setEnabled(id, true)
        }
        fetch(input: input)
        schedule()
    }

    private var isCurrent: Bool {
        guard active, !sleeping, let delegate else { return false }
        return delegate.model.menuBar.isEnabled(id)
            && delegate.model.launcherModules?.isRegisteredCommandEnabled(.init(rawValue: command.id)) == true
    }

    func stop() {
        active = false
        observers.removeAll()
        suspend()
        snapshot = nil
        delegate?.model.menuBar.unregister(owner: owner)
    }

    private func suspend() {
        timer?.cancel(); timer = nil
        queued = nil
        job?.cancel()
    }

    private func resume() {
        guard isCurrent else { return }
        fetch(input: .init(type: .background))
        schedule()
    }

    private func schedule() {
        guard isCurrent, timer == nil, let interval = command.backgroundIntervalSeconds else { return }
        timer = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(max(60, interval)), tolerance: .seconds(10)) }
                catch { return }
                guard let self, self.isCurrent else { return }
                self.fetch(input: .init(type: .background))
            }
        }
    }

    private func fetch(input: MacOSReviewedCommandLifecycle.Input, action: String? = nil, expected: Menu? = nil, rightClick: Bool = false) {
        guard isCurrent else { return }
        if job != nil {
            if let action, let expected { queued = (action, expected, rightClick) }
            return
        }
        job = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.job = nil
                if let queued = self.queued {
                    self.queued = nil
                    if self.snapshot?.items == queued.menu.items {
                        self.fetch(input: .init(), action: queued.action, expected: queued.menu, rightClick: queued.rightClick)
                    }
                }
            }
            let mailbox = MacOSReviewedViewSession.Mailbox()
            var next: Menu?
            var delivered = false
            let presentation = MacOSReviewedViewSession.Presentation(mailbox: mailbox, isActive: { [weak self] in
                self?.isCurrent == true && !Task.isCancelled
            }) { frame, revision in
                guard let menu = frame.menu, frame.isLoading != true else { return }
                if let action, !delivered {
                    guard expected?.items == menu.items else {
                        mailbox.submit(.finish, revision: revision)
                        next = menu
                        return
                    }
                    delivered = mailbox.submit(.action(.menuAction(action, rightClick: rightClick)), revision: revision)
                } else {
                    next = menu
                    mailbox.submit(.finish, revision: revision)
                }
            }
            do {
                try await MacOSReviewedViewSession.$presentation.withValue(presentation) {
                    try await MacOSExtensionInvocation.run(self.backend, installation: self.installation, commandID: self.command.id, input: input)
                }
                if !Task.isCancelled, self.isCurrent, let next { self.publish(next) }
            } catch {}
        }
    }

    private func publish(_ value: Menu?) {
        let changed = snapshot?.items != value?.items
        snapshot = value
        let icon = ExtensionPageIcon.symbol(value?.icon) ?? (value?.title?.isEmpty != false ? "puzzlepiece.extension" : nil)
        delegate?.model.menuBar.update(id: id, presentation: .init(title: value?.title ?? "", symbol: icon,
            toolTip: value?.tooltip ?? command.title, isVisible: value?.visible == true))
        if changed { delegate?.model.menuBar.refreshTrackingMenu(id: id) }
    }

    private func commands(_ items: [Menu.Item]) -> [MenuBarCommand] {
        items.flatMap { item -> [MenuBarCommand] in
            switch item.kind {
            case .separator: return [.separator]
            case .section:
                let title = item.title.flatMap { $0.isEmpty ? nil : $0 }
                return (title.map { [.heading($0)] } ?? []) + commands(item.children ?? [])
            case .submenu: return [.init(title: item.title ?? "", symbol: ExtensionPageIcon.symbol(item.icon),
                                          children: commands(item.children ?? []))]
            case .item:
                let expected = snapshot
                let key = item.shortcut?.key ?? ""
                let masks: [String: NSEvent.ModifierFlags] = ["cmd": .command, "ctrl": .control, "opt": .option, "shift": .shift]
                let modifiers: NSEvent.ModifierFlags = (item.shortcut?.modifiers ?? []).reduce(into: []) {
                    if let flag = masks[$1] { $0.insert(flag) }
                }
                @MainActor func make(_ leaf: Menu.Item, alternate: Bool) -> MenuBarCommand {
                    let perform: (Bool) -> Void = { [weak self] rightClick in
                        MainActor.assumeIsolated {
                            guard let self, self.snapshot?.items == expected?.items, leaf.enabled == true else { return }
                            self.fetch(input: .init(), action: leaf.id, expected: expected, rightClick: rightClick)
                        }
                    }
                    return .init(title: leaf.title ?? "", symbol: ExtensionPageIcon.symbol(leaf.icon), enabled: leaf.enabled == true,
                        checked: leaf.checked == true, keyEquivalent: key.count == 1 ? key : "",
                        keyModifiers: alternate ? modifiers.union(.option) : modifiers,
                        subtitle: leaf.subtitle, tooltip: leaf.tooltip, isAlternate: alternate,
                        rightAction: leaf.enabled == true ? { perform(true) } : nil, action: { perform(false) })
                }
                return [make(item, alternate: false)] + (item.alternates ?? []).map { make($0, alternate: true) }
            }
        }
    }
}

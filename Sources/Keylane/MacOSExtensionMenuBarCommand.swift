import AppKit
import Combine
import KeylaneCore
import SwiftUI

/// Keep a bounded guest while tracking. A click that requires fresh admission
/// must still match the rebuilt menu before dispatch.
@MainActor
final class MacOSExtensionMenuBarCommand {
    typealias Menu = MacOSReviewedViewSession.Menu
    private let installation: RaycastStoreInstallation
    private let command: RaycastExtensionManifest.Command
    private let backend: RaycastStoreInstallCoordinator
    private weak var delegate: Delegate?
    private var job: Task<Void, Never>?
    private var refreshSchedule: ExtensionRefreshSchedule?
    private var timer: Task<Void, Never>?
    private var queued: (action: String, menu: Menu, rightClick: Bool)?
    private var manualRefresh = ExtensionRefreshSchedule.MenuRefresh()
    private var tracking = false
    // A reopen can arrive after .finish was sent but before the job returns.
    private var finishingFrame = false
    private var liveFrame: (mailbox: MacOSReviewedViewSession.Mailbox, revision: Int)?
    private var closeTask: Task<Void, Never>?
    private var active = false
    private var sleeping = false
    private var snapshot: Menu?
    private weak var currentMailbox: MacOSReviewedViewSession.Mailbox?
    private var receiptAvailable = false
    private var images = ExtensionPageImageCache()
    private var loadedSources = Set<String>()
    private var loadingImages: ExtensionPageImageCache?
    private var imageTask: Task<Void, Never>?
    private var observers: Set<AnyCancellable> = []

    init(installation: RaycastStoreInstallation, command: RaycastExtensionManifest.Command,
         backend: RaycastStoreInstallCoordinator, delegate: Delegate) {
        self.installation = installation; self.command = command
        self.backend = backend; self.delegate = delegate
        refreshSchedule = .init(kind: .menuBar, commandID: command.id, intervalSeconds: command.backgroundIntervalSeconds)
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
        if input.type == .userInitiated, !input.forwarded {
            MacOSReviewedMenuActivation.remember(command.id, preferences: .standard)
        }
        if !active {
            active = true
            delegate.model.menuBar.register(id: id, owner: owner, title: command.title, defaultVisible: true,
                presentation: .init(toolTip: command.title, isVisible: false), commands: { [weak self] in
                    self?.commands(self?.snapshot?.items ?? []) ?? []
                })
            delegate.model.menuBar.observeOpening(id: id) { [weak self] in
                self?.opened()
            }
            delegate.model.menuBar.observeClosing(id: id) { [weak self] in self?.closed() }
            delegate.model.menuBar.observeEnabled(id: id) { [weak self] enabled in
                if enabled { Task { @MainActor [weak self] in self?.resume() } } else { self?.suspend() }
            }
            // Published emits before assignment. Invalidate synchronously using the
            // emitted value, then recheck the stored receipt after assignment on resume.
            let store = delegate.model.extensionStore
            receiptAvailable = store.menuArtworkAllowed(installation)
            store.menuArtworkAvailability(installation).dropFirst().sink { [weak self] allowed in
                guard let self else { return }
                self.receiptAvailable = allowed
                if allowed {
                    Task { @MainActor [weak self] in self?.resume() }
                } else {
                    self.suspend(keepTracking: true)
                }
            }.store(in: &observers)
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
        if input.type == .userInitiated, !input.forwarded, !delegate.model.menuBar.isEnabled(id) {
            delegate.model.menuBar.setEnabled(id, true)
        }
        fetch(input: input)
        schedule()
    }

    private var isCurrent: Bool {
        guard active, !sleeping, let delegate else { return false }
        return receiptAvailable && delegate.model.extensionStore.menuArtworkAllowed(installation)
            && delegate.model.menuBar.isEnabled(id)
            && delegate.model.launcherModules?.isRegisteredCommandEnabled(.init(rawValue: command.id)) == true
    }

    func stop() {
        active = false
        observers.removeAll()
        suspend()
        snapshot = nil
        delegate?.model.menuBar.unregister(owner: owner)
    }

    private func opened() {
        guard isCurrent else { return }
        closeTask?.cancel()
        tracking = true
        fetch(input: .init(type: .background))
    }

    private func closed() {
        tracking = false
        publish(snapshot)
        // AppKit can end tracking before invoking the selected item's handler.
        closeTask?.cancel()
        closeTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            guard let self, !self.tracking else { return }
            self.finishTrackingFrame()
            self.closeTask = nil
        }
    }

    private func finishTrackingFrame() {
        guard let frame = liveFrame else { return }
        liveFrame = nil
        finishingFrame = frame.mailbox.submit(.finish, revision: frame.revision)
    }

    private func cancelArtwork() {
        imageTask?.cancel(); imageTask = nil
        loadingImages?.reset(); loadingImages = nil
    }

    private func suspend(keepTracking: Bool = false) {
        if !keepTracking { tracking = false }
        currentMailbox = nil
        cancelArtwork()
        images.reset()
        loadedSources.removeAll()
        delegate?.model.menuBar.clearMenuImages(id: id)
        closeTask?.cancel(); closeTask = nil
        liveFrame = nil
        timer?.cancel(); timer = nil
        queued = nil
        manualRefresh = .init()
        job?.cancel()
    }

    private func resume() {
        guard isCurrent else { return }
        fetch(input: .init(type: .background))
        schedule()
    }

    private func schedule() {
        guard isCurrent, timer == nil, refreshSchedule != nil else { return }
        timer = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                await self?.job?.value
                guard !Task.isCancelled, let delay = self?.refreshSchedule?.delaySeconds else { return }
                do { try await Task.sleep(for: .seconds(delay), tolerance: .seconds(min(10, delay / 10))) }
                catch { return }
                guard let self, self.isCurrent else { return }
                self.fetch(input: .init(type: .background))
            }
        }
    }

    private func fetch(input: MacOSReviewedCommandLifecycle.Input, action: String? = nil, expected: Menu? = nil, rightClick: Bool = false) {
        guard isCurrent else { return }
        if job != nil {
            if action == nil { manualRefresh.request(input) }
            if let action, let expected, snapshot?.items == expected.items {
                if let frame = liveFrame, frame.mailbox.submitMenuClick(action, rightClick: rightClick, revision: frame.revision) {
                    liveFrame = nil
                    return
                }
                queued = (action, expected, rightClick)
                finishTrackingFrame()
            }
            return
        }
        job = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.currentMailbox = nil
                self.cancelArtwork()
                // Reauthorization can race with the cancelled run winding down.
                let reopen = Task.isCancelled ? self.isCurrent : self.finishingFrame && self.tracking
                self.finishingFrame = false
                self.job = nil
                self.liveFrame = nil
                if let queued = self.queued {
                    self.queued = nil
                    if self.snapshot?.items == queued.menu.items {
                        self.fetch(input: .init(), action: queued.action, expected: queued.menu, rightClick: queued.rightClick)
                    }
                } else if let input = self.manualRefresh.take() {
                    self.fetch(input: input)
                } else if reopen {
                    self.fetch(input: .init(type: .background))
                }
            }
            guard !Task.isCancelled, self.isCurrent else { return }
            let mailbox = MacOSReviewedViewSession.Mailbox()
            self.currentMailbox = mailbox
            var next: (menu: Menu, images: ExtensionPageImageCache)?
            var access: MacOSReviewedViewSession.ArtworkAccess?
            var delivered = false
            let presentation = MacOSReviewedViewSession.Presentation(mailbox: mailbox, isActive: { [weak self] in
                self?.currentMailbox === mailbox && self?.isCurrent == true && !Task.isCancelled
            }, artwork: { access = $0 }) { [weak self] frame, revision in
                guard let self, self.isCurrent, self.currentMailbox === mailbox else { return }
                self.cancelArtwork()
                self.liveFrame = nil
                guard let menu = frame.menu, frame.isLoading != true else { return }
                let checkingAction = action != nil && !delivered
                if let action, checkingAction, expected?.items == menu.items {
                    delivered = mailbox.submit(.action(.menuAction(action, rightClick: rightClick)), revision: revision)
                    return
                }

                let staged = ExtensionPageImageCache()
                @MainActor func ready() {
                    next = (menu, staged)
                    if !checkingAction && self.tracking && self.queued == nil && menu.visible {
                        self.liveFrame = (mailbox, revision)
                        self.publish(menu, staged: staged)
                    } else {
                        self.finishingFrame = mailbox.submit(.finish, revision: revision) && !self.tracking
                    }
                }
                guard let access, !Self.artworkSources(menu).isEmpty else { ready(); return }
                self.loadingImages = staged
                self.imageTask = Task { @MainActor in
                    await Self.preloadArtwork(menu, access: access, images: staged)
                    guard !Task.isCancelled, self.loadingImages === staged, self.isCurrent else { return }
                    self.loadingImages = nil
                    self.imageTask = nil
                    if !access.isCurrent { staged.reset() }
                    ready()
                }
            }
            do {
                try await MacOSReviewedViewSession.$presentation.withValue(presentation) {
                    try await MacOSExtensionInvocation.run(self.backend, installation: self.installation, commandID: self.command.id, input: input)
                }
                guard !Task.isCancelled, self.isCurrent else { return }
                if action == nil { self.refreshSchedule?.record(success: next != nil) }
                if let next { self.publish(next.menu, staged: next.images) }
            } catch is CancellationError {
            } catch {
                if action == nil, !Task.isCancelled, self.isCurrent { self.refreshSchedule?.record(success: false) }
            }
        }
    }

    private func publish(_ value: Menu?, staged: ExtensionPageImageCache? = nil) {
        var changed = snapshot?.items != value?.items
        if let value, let staged, images !== staged {
            // Packaged bytes are immutable for this installation generation.
            // Avoid re-encoding every poster to TIFF on the main thread.
            let available = Set(Self.artworkSources(value).filter { staged.contains($0) })
            changed = changed || available != loadedSources
            loadedSources = available
            images.reset()
            images = staged
        }
        snapshot = value
        if tracking {
            // Update the menu while keeping the status item anchor stationary.
            if changed { delegate?.model.menuBar.refreshTrackingMenu(id: id) }
            return
        }
        let presentation = Self.statusPresentation(value, title: command.title, allowed: isCurrent, images: images)
        delegate?.model.menuBar.update(id: id, presentation: presentation)
    }

    static func statusPresentation(_ menu: Menu?, title: String, allowed: Bool,
                                   images: ExtensionPageImageCache) -> MenuBarPresentation {
        let light = menu?.iconArtwork?.source ?? menu?.icon
        let dark = menu?.iconArtwork?.darkSource ?? light
        let fallback = ExtensionPageIcon.symbol(menu?.iconArtwork?.fallback)
            ?? (menu?.title?.isEmpty != false ? "puzzlepiece.extension" : nil)
        let visible = menu?.visible == true
        func cached(_ source: String?) -> NSImage? {
            guard allowed, visible, let source else { return nil }
            return images.cached(source)
        }
        return .init(title: menu?.title ?? "", symbol: ExtensionPageIcon.symbol(light) ?? fallback,
                     toolTip: menu?.tooltip ?? title, isVisible: visible,
                     lightImage: cached(light), darkImage: cached(dark),
                     darkSymbol: ExtensionPageIcon.symbol(dark) ?? fallback,
                     hasMenu: menu?.items.isEmpty == false,
                     lightTint: ExtensionPageIcon.color(menu?.iconArtwork?.tintColor).map { NSColor($0) },
                     darkTint: ExtensionPageIcon.color(menu?.iconArtwork?.darkTintColor).map { NSColor($0) },
                     mask: menu?.iconArtwork?.mask)
    }

    // This cache is scoped to this menu command and populated only while the
    // current guest ticket is live. Never start remote image requests here.
    static func artworkSources(_ menu: Menu) -> [String] {
        var sources: [String] = []
        func appendIcon(_ icon: MacOSReviewedViewSession.Artwork?) {
            guard let icon else { return }
            for source in [icon.source, icon.darkSource].compactMap({ $0 }) {
                let local = source.hasPrefix("/assets/") || source.hasPrefix("file:///assets/") ||
                    (!source.hasPrefix("/") && !source.contains(":"))
                if local, ExtensionPageIcon.symbol(source) == nil, !sources.contains(source), sources.count < 32 {
                    sources.append(source)
                }
            }
        }
        func collect(_ items: [Menu.Item]) {
            for item in items {
                appendIcon(item.iconArtwork)
                collect(item.children ?? []); collect(item.alternates ?? [])
            }
        }
        if menu.visible { appendIcon(menu.iconArtwork) }
        collect(menu.items)
        return sources
    }

    static func preloadArtwork(_ menu: Menu, access: MacOSReviewedViewSession.ArtworkAccess,
                               images: ExtensionPageImageCache) async {
        for source in artworkSources(menu) {
            guard !Task.isCancelled, access.isCurrent else { return }
            _ = await images.artwork(source, access: access)
        }
    }

    static func imageFor(_ item: Menu.Item, dark: Bool, allowed: Bool, images: ExtensionPageImageCache) -> (symbol: String?, image: NSImage?, color: NSColor?) {
        let source = dark ? item.iconArtwork?.darkSource ?? item.iconArtwork?.source ?? item.icon : item.iconArtwork?.source ?? item.icon
        let image = allowed ? source.flatMap { images.cached($0) } : nil
        let symbol = ExtensionPageIcon.symbol(source) ?? ExtensionPageIcon.symbol(item.iconArtwork?.fallback)
        let tint = dark ? item.iconDarkTint ?? item.iconTint : item.iconTint
        let color = tint.flatMap { ExtensionPageIcon.color($0) }.map { NSColor($0) }
        return (symbol, image, color)
    }

    // Sections flatten into the current menu level; submenus get their own level.
    static func sectionLayout(_ items: [Menu.Item], leaf: (Menu.Item) -> [MenuBarCommand]) -> [MenuBarCommand] {
        var result: [MenuBarCommand] = []
        func append(_ nodes: [Menu.Item]) {
            for item in nodes {
                switch item.kind {
                case .separator: result.append(.separator)
                case .section:
                    if !result.isEmpty, result.last?.isSeparator != true { result.append(.separator) }
                    if let title = item.title, !title.isEmpty { result.append(.heading(title)) }
                    append(item.children ?? [])
                case .item, .submenu: result.append(contentsOf: leaf(item))
                }
            }
        }
        append(items)
        return result
    }

    static func submenuCommand(title: String, symbol: String?, children: [MenuBarCommand],
                               subtitle: String? = nil, tooltip: String? = nil,
                               key: String = "", modifiers: NSEvent.ModifierFlags = [],
                               image: NSImage? = nil, color: NSColor? = nil) -> MenuBarCommand {
        .init(title: title, symbol: symbol, enabled: !children.isEmpty, children: children,
              keyEquivalent: key.count == 1 ? key : "", keyModifiers: modifiers, iconColor: color, image: image,
              subtitle: subtitle, tooltip: tooltip)
    }

    private func commands(_ items: [Menu.Item]) -> [MenuBarCommand] {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let allowed = isCurrent
        return Self.sectionLayout(items) { item in
            // AppKit distinguishes keypad Enter from Return and uses the modifier mask for Shift.
            let key = item.shortcut.flatMap { shortcut -> String? in
                if shortcut.key == "enter" { return "\u{3}" }
                if shortcut.key.count == 1 { return shortcut.key.lowercased() }
                return MacOSLauncherExtensionPage.keyboardShortcut(shortcut).map { String($0.key.character) }
            } ?? ""
            let masks: [String: NSEvent.ModifierFlags] = ["cmd": .command, "ctrl": .control, "opt": .option, "shift": .shift]
            let modifiers: NSEvent.ModifierFlags = (item.shortcut?.modifiers ?? []).reduce(into: []) {
                if let flag = masks[$1] { $0.insert(flag) }
            }
            switch item.kind {
            case .submenu:
                let children = commands(item.children ?? [])
                let icon = Self.imageFor(item, dark: dark, allowed: allowed, images: images)
                return [Self.submenuCommand(title: item.title ?? "", symbol: icon.symbol,
                                            children: children, subtitle: item.subtitle, tooltip: item.tooltip,
                                            key: key, modifiers: modifiers, image: icon.image, color: icon.color)]
            case .item:
                let expected = snapshot
                @MainActor func make(_ leaf: Menu.Item, alternate: Bool) -> MenuBarCommand {
                    let perform: (Bool) -> Void = { [weak self] rightClick in
                        MainActor.assumeIsolated {
                            guard let self, self.snapshot?.items == expected?.items, leaf.enabled == true else { return }
                            self.fetch(input: .init(), action: leaf.id, expected: expected, rightClick: rightClick)
                        }
                    }
                    let icon = Self.imageFor(leaf, dark: dark, allowed: allowed, images: images)
                    return .init(title: leaf.title ?? "", symbol: icon.symbol, enabled: leaf.enabled == true,
                        checked: leaf.checked == true, keyEquivalent: key.count == 1 ? key : "",
                        keyModifiers: alternate ? modifiers.union(.option) : modifiers,
                        iconColor: icon.color, image: icon.image, subtitle: leaf.subtitle, tooltip: leaf.tooltip, isAlternate: alternate,
                        rightAction: leaf.enabled == true ? { perform(true) } : nil, action: { perform(false) })
                }
                return [make(item, alternate: false)] + (item.alternates ?? []).map { make($0, alternate: true) }
            case .section, .separator: return [] // Handled by sectionLayout.
            }
        }
    }

}

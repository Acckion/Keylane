import AppKit
import Combine

struct MenuBarPresentation: Equatable {
    var title = ""
    var symbol: String?
    var toolTip: String
    var isVisible = true
    var lightImage: NSImage? = nil
    var darkImage: NSImage? = nil
    var darkSymbol: String? = nil
    var hasMenu = true
    var lightTint: NSColor?
    var darkTint: NSColor?
    var mask: String?
}

struct MenuBarCommand {
    let title: String
    var symbol: String? = nil
    var enabled = true
    var checked = false
    var children: [MenuBarCommand] = []
    var keyEquivalent = ""
    var keyModifiers: NSEvent.ModifierFlags = .command
    var iconColor: NSColor? = nil
    var image: NSImage? = nil
    var isSectionHeader = false
    var isSeparator = false
    var subtitle: String? = nil
    var tooltip: String? = nil
    var isAlternate = false
    var rightAction: (() -> Void)? = nil
    var action: (() -> Void)? = nil
    static var separator: Self { Self(title: "", isSeparator: true) }
    static func heading(_ title: String) -> Self { Self(title: title, enabled: false, isSectionHeader: true) }
}

/// Native status items share one lifecycle. Providers return cached UI data only;
/// fetching, permissions and refresh scheduling belong to the owning module.
final class MenuBarRegistry: NSObject, ObservableObject, NSMenuDelegate {
    struct Descriptor: Identifiable { let id: String; let owner: String; let title: String }
    private final class Registration {
        let descriptor: Descriptor
        let defaultVisible: Bool
        var presentation: MenuBarPresentation
        var commands: () -> [MenuBarCommand]
        var item: NSStatusItem?
        var appearanceObservation: NSKeyValueObservation?
        var enabledChanged: ((Bool) -> Void)?
        var opened: (() -> Void)?
        var closed: (() -> Void)?
        weak var trackingMenu: NSMenu?
        var dropTypes: [NSPasteboard.PasteboardType] = []
        var dropHandler: ((NSPasteboard) -> Bool)?
        init(_ descriptor: Descriptor, defaultVisible: Bool, presentation: MenuBarPresentation, commands: @escaping () -> [MenuBarCommand]) {
            self.descriptor = descriptor; self.defaultVisible = defaultVisible; self.presentation = presentation; self.commands = commands
        }
    }
    private final class Action: NSObject {
        let perform: () -> Void
        init(_ perform: @escaping () -> Void) { self.perform = perform }
        @objc func invoke(_ sender: NSMenuItem) { if sender.isEnabled { perform() } }
    }
    @Published private(set) var descriptors: [Descriptor] = []
    private var registrations: [String: Registration] = [:]
    private weak var highlightedContextRow: MenuBarContextRow?
    private let preferences: UserDefaults
    init(preferences: UserDefaults = .standard) { self.preferences = preferences }
    func register(id: String, owner: String, title: String, defaultVisible: Bool, presentation: MenuBarPresentation, commands: @escaping () -> [MenuBarCommand]) {
        precondition(Thread.isMainThread)
        if let entry = registrations[id] {
            precondition(entry.descriptor.owner == owner, "Menu bar ID belongs to another module")
            entry.commands = commands; update(id: id, presentation: presentation); return
        }
        let descriptor = Descriptor(id: id, owner: owner, title: title)
        registrations[id] = Registration(descriptor, defaultVisible: defaultVisible, presentation: presentation, commands: commands)
        descriptors = registrations.values.map(\.descriptor).sorted { $0.id < $1.id }
        reconcile(id)
    }
    func setDropHandler(id: String, types: [NSPasteboard.PasteboardType], receive: @escaping (NSPasteboard) -> Bool) {
        guard let entry = registrations[id] else { return }
        entry.dropTypes = types; entry.dropHandler = receive
        if let button = entry.item?.button { installDropTarget(entry, button: button) }
    }
    private func installDropTarget(_ entry: Registration, button: NSStatusBarButton) {
        button.subviews.filter { $0 is MenuBarDropTarget }.forEach { $0.removeFromSuperview() }
        guard let handler = entry.dropHandler else { return }
        let target = MenuBarDropTarget(frame: button.bounds)
        target.autoresizingMask = [.width, .height]; target.button = button; target.receive = handler
        target.registerForDraggedTypes(entry.dropTypes); button.addSubview(target)
    }
    func isEnabled(_ id: String) -> Bool {
        (preferences.object(forKey: "menuBar.visible." + id) as? Bool) ?? registrations[id]?.defaultVisible ?? false
    }
    func observeEnabled(id: String, _ changed: @escaping (Bool) -> Void) { registrations[id]?.enabledChanged = changed }
    func observeOpening(id: String, _ opened: @escaping () -> Void) { registrations[id]?.opened = opened }
    func observeClosing(id: String, _ closed: @escaping () -> Void) { registrations[id]?.closed = closed }
    func setEnabled(_ id: String, _ enabled: Bool) {
        precondition(Thread.isMainThread)
        guard let registration = registrations[id], isEnabled(id) != enabled else { return }
        objectWillChange.send(); preferences.set(enabled, forKey: "menuBar.visible." + id); reconcile(id)
        registration.enabledChanged?(enabled)
    }
    func update(id: String, presentation: MenuBarPresentation) {
        precondition(Thread.isMainThread)
        guard let entry = registrations[id], entry.presentation != presentation else { return }
        entry.presentation = presentation; reconcile(id)
    }
    func unregister(owner: String) {
        precondition(Thread.isMainThread)
        for id in registrations.keys.filter({ registrations[$0]?.descriptor.owner == owner }) {
            removeItem(registrations[id]!); registrations.removeValue(forKey: id)
        }
        descriptors = registrations.values.map(\.descriptor).sorted { $0.id < $1.id }
    }
    func shutdown() {
        for entry in registrations.values { removeItem(entry) }
        registrations = [:]; descriptors = []
    }
    private func reconcile(_ id: String) {
        guard let entry = registrations[id] else { return }
        guard isEnabled(id), entry.presentation.isVisible else { removeItem(entry); return }
        if entry.item == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.autosaveName = "Keylane." + id
            entry.item = item
            entry.appearanceObservation = item.button?.observe(\.effectiveAppearance) { [weak entry] button, _ in
                guard let entry, entry.item?.button === button else { return }
                Self.apply(entry.presentation, to: button, title: entry.descriptor.title, dark: Self.isDark(button))
            }
            item.isVisible = true
        }
        apply(entry)
    }
    static func menu(for value: MenuBarPresentation, id: String, existing: NSMenu?) -> NSMenu? {
        guard value.hasMenu else {
            if let existing {
                clearMenuImages(in: existing)
                existing.delegate = nil
                existing.cancelTracking()
                existing.removeAllItems()
            }
            return nil
        }
        if let existing { return existing }
        let menu = NSMenu()
        menu.identifier = NSUserInterfaceItemIdentifier(id)
        return menu
    }
    private static func isDark(_ button: NSButton) -> Bool {
        button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
    private func apply(_ entry: Registration) {
        guard let item = entry.item, let button = item.button else { return }
        let value = entry.presentation
        let menu = Self.menu(for: value, id: entry.descriptor.id, existing: item.menu)
        if item.menu !== menu {
            entry.trackingMenu = nil
            menu?.delegate = self
            item.menu = menu
        }
        item.length = value.title.isEmpty ? NSStatusItem.squareLength : NSStatusItem.variableLength
        Self.apply(value, to: button, title: entry.descriptor.title, dark: Self.isDark(button))
        installDropTarget(entry, button: button)
    }
    private static func artwork(_ source: NSImage, side: CGFloat, tint: NSColor?, mask: String? = nil) -> NSImage {
        let scale = side / max(source.size.width, source.size.height)
        let size = NSSize(width: source.size.width * scale, height: source.size.height * scale)
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            if mask == "circle" { NSBezierPath(ovalIn: rect).addClip() }
            if mask == "roundedRectangle" { NSBezierPath(roundedRect: rect, xRadius: side / 5, yRadius: side / 5).addClip() }
            let target = NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                                width: size.width, height: size.height)
            source.draw(in: target)
            if let tint {
                tint.setFill()
                target.fill(using: .sourceIn)
            }
            return true
        }
    }

    static func apply(_ value: MenuBarPresentation, to button: NSButton, title: String, dark: Bool) {
        let source = dark ? value.darkImage : value.lightImage
        let symbol = dark ? value.darkSymbol ?? value.symbol : value.symbol
        let tint = dark ? value.darkTint ?? value.lightTint : value.lightTint
        let image: NSImage?
        if let source, source.size.width > 0, source.size.height > 0 {
            image = artwork(source, side: 18, tint: tint, mask: value.mask)
        } else if let symbol, let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: title) {
            image = tint.map { artwork(icon, side: 18, tint: $0, mask: value.mask) } ?? icon
            image?.isTemplate = tint == nil
        } else {
            image = nil
        }
        button.image = image
        button.title = value.title.isEmpty || image == nil ? value.title : " " + value.title
        button.imagePosition = .imageLeading
        button.toolTip = value.toolTip
        button.setAccessibilityLabel(title + (value.title.isEmpty ? "" : "，" + value.title))
    }
    private func removeItem(_ entry: Registration) {
        entry.appearanceObservation = nil
        clearMenuImages(id: entry.descriptor.id)
        guard let item = entry.item else { return }
        item.button?.image = nil
        item.menu?.cancelTracking(); item.menu?.delegate = nil; item.menu?.removeAllItems(); item.menu = nil
        NSStatusBar.system.removeStatusItem(item); entry.item = nil; entry.trackingMenu = nil
    }
    func menuWillOpen(_ menu: NSMenu) {
        guard let id = menu.identifier?.rawValue else { return }
        registrations[id]?.trackingMenu = menu
        registrations[id]?.opened?()
    }
    func menuDidClose(_ menu: NSMenu) {
        guard let id = menu.identifier?.rawValue else { return }
        guard let entry = registrations[id], entry.trackingMenu === menu else { return }
        entry.trackingMenu = nil
        entry.closed?()
    }
    func refreshTrackingMenu(id: String) {
        registrations[id]?.trackingMenu?.update()
    }
    func clearMenuImages(id: String) {
        guard let entry = registrations[id] else { return }
        entry.presentation.lightImage = nil
        entry.presentation.darkImage = nil
        if let button = entry.item?.button {
            Self.apply(entry.presentation, to: button, title: entry.descriptor.title, dark: Self.isDark(button))
        }
        if let menu = entry.trackingMenu ?? entry.item?.menu { Self.clearMenuImages(in: menu) }
    }
    static func clearMenuImages(in menu: NSMenu) {
        for item in menu.items {
            if let submenu = item.submenu { clearMenuImages(in: submenu) }
            if item.image != nil {
                item.image = nil
                item.view?.needsDisplay = true
            }
        }
    }
    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        highlightedContextRow?.highlighted = false
        highlightedContextRow = item?.view as? MenuBarContextRow
        highlightedContextRow?.highlighted = true
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let id = menu.identifier?.rawValue, let entry = registrations[id] else { return }
        Self.clearMenuImages(in: menu)
        menu.removeAllItems()
        populate(menu, with: entry.commands())
    }
    private func populate(_ menu: NSMenu, with commands: [MenuBarCommand]) {
        menu.autoenablesItems = false
        for command in commands {
            if command.isSeparator { menu.addItem(.separator()); continue }
            if command.isSectionHeader { menu.addItem(.sectionHeader(title: command.title)); continue }
            let item = NSMenuItem(title: command.title, action: nil, keyEquivalent: command.keyEquivalent)
            item.keyEquivalentModifierMask = command.keyModifiers
            item.isAlternate = command.isAlternate
            item.subtitle = command.subtitle
            item.toolTip = command.tooltip
            item.isEnabled = command.enabled; item.state = command.checked ? .on : .off
            if let image = command.image, image.size.width > 0, image.size.height > 0 {
                item.image = Self.artwork(image, side: 16, tint: command.iconColor)
            } else if let symbol = command.symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
                if let color = command.iconColor {
                    item.image = image.withSymbolConfiguration(.init(paletteColors: [color])) ?? image
                    item.image?.isTemplate = false
                } else {
                    item.image = image
                }
            }
            if item.image != nil {
                if #available(macOS 27.0, *),
                   item.responds(to: NSSelectorFromString("setPreferredImageVisibility:")) {
                    // NSMenuItemImageVisibilityVisible in the macOS 27 AppKit header.
                    item.setValue(1, forKey: "preferredImageVisibility")
                }
            }
            if !command.children.isEmpty {
                let submenu = NSMenu()
                submenu.delegate = self
                populate(submenu, with: command.children)
                item.submenu = submenu
            }
            if let action = command.action { let target = Action(action); item.target = target; item.action = #selector(Action.invoke(_:)); item.representedObject = target }
            if command.enabled, let primary = command.action, let secondary = command.rightAction {
                item.view = MenuBarContextRow(item: item, primary: primary, secondary: secondary)
            }
            menu.addItem(item)
        }
    }
    // Internal inspection used by isolated integration checks, never exposing calendar content.
    func nativeItem(id: String) -> NSStatusItem? { registrations[id]?.item }
}

/// AppKit delivers secondary mouse events to a menu item's view. Only rows
/// that need two callbacks use this renderer; built-in menus stay native.
private final class MenuBarContextRow: NSView {
    private weak var item: NSMenuItem?
    private let primary: () -> Void
    private let secondary: () -> Void
    private let shortcut: String
    private var pressed: Int?
    var highlighted = false { didSet { if oldValue != highlighted { needsDisplay = true } } }

    init(item: NSMenuItem, primary: @escaping () -> Void, secondary: @escaping () -> Void) {
        self.item = item
        self.primary = primary
        self.secondary = secondary
        let flags = item.keyEquivalentModifierMask
        shortcut = item.keyEquivalent.isEmpty ? "" :
            (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "") +
            (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "") + item.keyEquivalent.uppercased()
        let font = NSFont.menuFont(ofSize: 0)
        let titleWidth = (item.title as NSString).size(withAttributes: [.font: font]).width
        let subtitleWidth = ((item.subtitle ?? "") as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width
        let keyWidth = (shortcut as NSString).size(withAttributes: [.font: font]).width
        super.init(frame: NSRect(x: 0, y: 0, width: min(480, max(140, max(titleWidth, subtitleWidth) + keyWidth + 74)),
                                 height: item.subtitle == nil ? 22 : 36))
        autoresizingMask = [.width]
        toolTip = item.toolTip
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(item.title)
        setAccessibilityHelp(item.toolTip)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let item else { return }
        let active = highlighted || item.isHighlighted
        if active {
            NSColor.selectedContentBackgroundColor.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 5, yRadius: 5).fill()
        }
        let text = active ? NSColor.alternateSelectedControlTextColor : NSColor.labelColor
        let secondaryText = active ? text : NSColor.secondaryLabelColor
        let font = NSFont.menuFont(ofSize: 0)
        let shortcutWidth = (shortcut as NSString).size(withAttributes: [.font: font]).width
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let titleY: CGFloat = item.subtitle == nil ? (bounds.height - 16) / 2 : bounds.height - 19
        func label(_ value: String, x: CGFloat, y: CGFloat, width: CGFloat, font: NSFont, color: NSColor) {
            (value as NSString).draw(with: NSRect(x: x, y: y, width: max(0, width), height: 16),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
        }
        if item.state == .on { label("✓", x: 10, y: titleY, width: 14, font: font, color: text) }
        let hasIcon = item.image != nil
        if let image = item.image {
            image.draw(in: NSRect(x: 26, y: titleY, width: 15, height: 15))
        }
        let left: CGFloat = hasIcon ? 47 : 28
        let width = bounds.width - left - shortcutWidth - 23
        label(item.title, x: left, y: titleY, width: width, font: font, color: text)
        if let subtitle = item.subtitle {
            label(subtitle, x: left, y: 3, width: width, font: .systemFont(ofSize: 11), color: secondaryText)
        }
        label(shortcut, x: bounds.width - shortcutWidth - 12, y: titleY, width: shortcutWidth + 2,
              font: font, color: secondaryText)
    }

    override func mouseDown(with event: NSEvent) { pressed = event.buttonNumber }
    override func rightMouseDown(with event: NSEvent) { pressed = event.buttonNumber }
    override func mouseUp(with event: NSEvent) { finish(event, action: primary) }
    override func rightMouseUp(with event: NSEvent) { finish(event, action: secondary) }
    override func accessibilityPerformPress() -> Bool {
        guard let item, item.isEnabled, let menu = item.menu else { return false }
        menu.cancelTracking()
        primary()
        return true
    }
    private func finish(_ event: NSEvent, action: () -> Void) {
        defer { pressed = nil }
        guard pressed == event.buttonNumber, bounds.contains(convert(event.locationInWindow, from: nil)),
              let item, item.isEnabled, let menu = item.menu else { return }
        menu.cancelTracking()
        action()
    }
}

/// A status-item-local destination; no global event tap or accessibility permission is required.
private final class MenuBarDropTarget: NSView {
    weak var button: NSStatusBarButton?
    var receive: ((NSPasteboard) -> Bool)?
    private var acceptedSequence: Int?
    override func mouseDown(with event: NSEvent) { button?.performClick(nil) }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard acceptedSequence != sender.draggingSequenceNumber else { return true }
        acceptedSequence = sender.draggingSequenceNumber
        return receive?(sender.draggingPasteboard) ?? false
    }
}

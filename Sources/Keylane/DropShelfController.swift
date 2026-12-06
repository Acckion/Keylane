import AppKit
import SwiftUI
import Combine
import KeylaneCore
import UniformTypeIdentifiers
import QuickLookThumbnailing
import ImageIO

final class DropShelfController: ObservableObject {
    enum AutomaticSource: Hashable { case screenshot, download }
    static let groupingSecondsRange = 1...3600
    @Published var screenshotGroupingSeconds: Int {
        didSet { preferences.set(screenshotGroupingSeconds, forKey: "dropShelf.screenshotGroupingSeconds") }
    }
    @Published var downloadGroupingSeconds: Int {
        didSet { preferences.set(downloadGroupingSeconds, forKey: "dropShelf.downloadGroupingSeconds") }
    }

    @Published var copyByDefault: Bool { didSet { preferences.set(copyByDefault, forKey: "dropShelf.copy"); updateDragOperations() } }
    @Published var keepOpen: Bool { didSet { preferences.set(keepOpen, forKey: "dropShelf.keepOpen") } }
    @Published var shakeEnabled: Bool { didSet { preferences.set(shakeEnabled, forKey: "dropShelf.shake") } }
    @Published var shakeSensitivity: ShelfShakeSensitivity { didSet { preferences.set(shakeSensitivity.rawValue, forKey: "dropShelf.shakeSensitivity") } }
    @Published var keyActivation: Bool { didSet { preferences.set(keyActivation, forKey: "dropShelf.keyActivation") } }
    @Published var activationKey: ShelfActivationKey { didSet { preferences.set(activationKey.rawValue, forKey: "dropShelf.activationKey") } }
    @Published var dropToNotch: Bool { didSet { preferences.set(dropToNotch, forKey: "dropShelf.notch"); if !dropToNotch { notchTarget?.hide() } } }
    @Published var notchHighlight: ShelfNotchHighlight { didSet { preferences.set(notchHighlight.rawValue, forKey: "dropShelf.notchHighlight") } }
    @Published var defaultPosition: ShelfDefaultPosition { didSet { preferences.set(defaultPosition.rawValue, forKey: "dropShelf.defaultPosition") } }
    @Published var addBehavior: ShelfAddBehavior { didSet { preferences.set(addBehavior.rawValue, forKey: "dropShelf.addBehavior") } }
    @Published var ignoredApps: [String: String] { didSet { preferences.set(ignoredApps, forKey: "dropShelf.ignoredApps") } }
    @Published var error = ""
    @Published private(set) var displayedShelfIDs: Set<UUID> = []
    @Published private(set) var managedShelves: [DropShelfStore.Shelf] = []
    @Published var selectedShelfID: UUID?
    @Published var shelfFilter = "all" { didSet { refreshManagement() } }
    @Published private(set) var managementActive = false
    func beginManagement(_ query: String) { managementActive = true; syncDisplayedShelves(); searchShelves(query) }
    func endManagement() { managementActive = false; pendingRemoval = nil; pendingRename = nil }
    @Published var pendingRemoval: DropShelfStore.Shelf?
    @Published var pendingRename: DropShelfStore.Shelf?
    private var managementQuery = ""
    private var launcherShelfOrder: [UUID]?
    var openManager: (() -> Void)?
    var selectedShelf: DropShelfStore.Shelf? { managedShelves.first { $0.id == selectedShelfID } }
    func searchShelves(_ query: String) { managementQuery = query; refreshManagement() }
    func launcherShown() {
        launcherShelfOrder = store?.shelves.map(\.id) ?? []
        refreshManagement()
    }
    func launcherHidden() { launcherShelfOrder = nil }

    private func shelvesInManagementOrder() -> [DropShelfStore.Shelf] {
        let shelves = store?.shelves ?? []
        guard var order = launcherShelfOrder else { return shelves }
        let byID = Dictionary(uniqueKeysWithValues: shelves.map { ($0.id, $0) })
        order.removeAll { byID[$0] == nil }
        let knownIDs = Set(order)
        // New shelves appear at the end without moving an existing pointer target.
        order.append(contentsOf: shelves.map(\.id).filter { !knownIDs.contains($0) })
        launcherShelfOrder = order
        return order.compactMap { byID[$0] }
    }

    func refreshManagement() {
        let terms = managementQuery.split(whereSeparator: \.isWhitespace).map(String.init)
        let values = shelvesInManagementOrder().filter { shelf in
            (shelfFilter == "all" || (shelfFilter == "pinned") == isShelfOpen(shelf.id)) && terms.allSatisfy { term in
                ([shelf.title] + shelf.items.flatMap { [$0.title, $0.value ?? "", $0.url?.path ?? ""] }).contains { $0.localizedStandardContains(term) }
            }
        }
        if managedShelves != values { managedShelves = values }
        if !values.contains(where: { $0.id == selectedShelfID }) { selectedShelfID = values.first?.id }
    }
    var managementGridColumns = 1
    func moveShelf(_ delta: Int, vertical: Bool = false) {
        guard !managedShelves.isEmpty else { return }
        let index = managedShelves.firstIndex { $0.id == selectedShelfID } ?? 0
        if let target = NavigationBounds.moveGrid(section: 0, item: index, by: delta, vertical: vertical,
                                                  columns: managementGridColumns, counts: [managedShelves.count]) {
            selectedShelfID = managedShelves[target.item].id
        }
    }
    func openSelectedShelf() { if let id = selectedShelfID { openManagedShelf(id) } }
    func openManagedShelf(_ id: UUID) {
        guard active, store?.shelf(id) != nil else { return }
        if managedShelves.contains(where: { $0.id == id }) { selectedShelfID = id }
        if let launcher = NSApp.delegate as? Delegate, launcher.window?.isVisible == true {
            launcher.hideLauncher()
        }
        reveal(id)
    }
    func toggleSelectedPin() { if let id = selectedShelfID { toggleManagedPin(id) } }
    func toggleManagedPin(_ id: UUID) {
        if isShelfOpen(id) {
            closeManagedShelf(id)
            return
        }
        guard active, store?.shelf(id) != nil else { return }
        guard let origin = availableDefaultShelfOrigin() else {
            error = "屏幕上没有足够空间放置暂存架。"
            return
        }
        reveal(id, activate: false, origin: origin, showDuration: 0.30)?.keepVisibleAfterDrop = true
    }
    func isShelfOpen(_ id: UUID) -> Bool { displayedShelfIDs.contains(id) }
    private func syncDisplayedShelves() {
        let visible = Set(windows.values.filter { $0.isVisible && !$0.isMiniaturized }.map(\.shelfID))
        guard visible != displayedShelfIDs else { return }
        displayedShelfIDs = visible
        refreshManagement()
    }
    private func availableDefaultShelfOrigin() -> NSPoint? {
        let mouse = NSEvent.mouseLocation
        let screens = NSScreen.screens
        let current = screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let ordered = [current].compactMap { $0 } + screens.filter { $0 != current }
        let occupied = windows.values.filter { $0.isVisible && !$0.isMiniaturized }.map(\.frame)
        for screen in ordered {
            let area = screen.visibleFrame
            let preferred = defaultPosition.origin(size: DropShelfWindow.compactSize, in: area, mouse: mouse)
            if let origin = Self.availableShelfOrigin(preferred: preferred, in: [area], avoiding: occupied) {
                return origin
            }
        }
        return nil
    }
    func recordUse(_ id: UUID) {
        do { try store?.markUsed(id) } catch { report(error) }
    }
    func closeManagedShelf(_ id: UUID) {
        guard let window = windows[id], let store else { return }
        do {
            try store.preserveEmptyShelf(id)
            window.dismissAnimated()
        } catch { report(error) }
    }
    func removeManagedShelf(_ id: UUID) {
        guard store?.shelf(id) != nil else { return }
        // Detach before closing: cancel imports normally, but do not retain/trim history.
        windows.removeValue(forKey: id)?.close()
        syncDisplayedShelves()
        do { try store?.deleteShelf(id) } catch { report(error) }
        pendingRemoval = nil
    }
    func renameManagedShelf(_ id: UUID, title: String) {
        guard store?.shelf(id) != nil else { pendingRename = nil; return }
        do { try store?.rename(id, title: title); windows[id]?.refresh(); pendingRename = nil } catch { report(error) }
    }
    private let preferences: UserDefaults
    private let directory: URL
    private(set) var store: DropShelfStore?
    private var windows: [UUID: DropShelfWindow] = [:]
    private var incomingGroups: [AutomaticSource: (shelfID: UUID, lastImport: TimeInterval)] = [:]
    private weak var registry: MenuBarRegistry?
    private var timer: Timer?
    private var automaticShelves = Set<UUID>()
    @discardableResult func createForDrag(nearPointer: Bool = true) -> DropShelfWindow? {
        let mouse = NSEvent.mouseLocation
        let screens = NSScreen.screens
        let current = screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let areas = [current].compactMap { $0?.visibleFrame }
            + screens.filter { $0 != current }.map(\.visibleFrame)
        let occupied = windows.values.filter { $0.isVisible && !$0.isMiniaturized }.map(\.frame)
        let origin = nearPointer ? Self.dragShelfOrigin(near: mouse, in: areas, avoiding: occupied)
            : areas.lazy.compactMap { area in
                let preferred = self.defaultPosition.origin(size: DropShelfWindow.compactSize, in: area, mouse: mouse)
                return Self.availableShelfOrigin(preferred: preferred, in: [area], avoiding: occupied)
            }.first
        guard let origin, let window = create(activate: false, origin: origin, dragEntry: nearPointer) else { return nil }
        automaticShelves.insert(window.shelfID)
        return window
    }
    static func dragShelfOrigin(near mouse: NSPoint, in areas: [NSRect], avoiding occupied: [NSRect]) -> NSPoint? {
        let preferred = NSPoint(x: mouse.x + 25, y: mouse.y - DropShelfWindow.compactSize.height / 2)
        return availableShelfOrigin(preferred: preferred, in: areas, avoiding: occupied)
    }
    private static func availableShelfOrigin(preferred: NSPoint, in areas: [NSRect], avoiding occupied: [NSRect]) -> NSPoint? {
        let size = DropShelfWindow.compactSize
        for area in areas where area.width >= size.width && area.height >= size.height {
            func clampX(_ x: CGFloat) -> CGFloat { min(max(x, area.minX), area.maxX - size.width) }
            func clampY(_ y: CGFloat) -> CGFloat { min(max(y, area.minY), area.maxY - size.height) }
            for gap: CGFloat in [10, 0] {
                let obstacles = occupied.map { $0.insetBy(dx: -gap, dy: -gap) }.filter { $0.intersects(area) }
                // Closest legal placements lie on the preferred axes, a screen edge,
                // or the edge of a shelf that blocks the preferred position.
                let xs = Set([area.minX, area.maxX - size.width, clampX(preferred.x)]
                    + obstacles.flatMap { [clampX($0.minX - size.width), clampX($0.maxX)] })
                let ys = Set([area.minY, area.maxY - size.height, clampY(preferred.y)]
                    + obstacles.flatMap { [clampY($0.minY - size.height), clampY($0.maxY)] })
                var best: NSPoint?
                var bestDistance = CGFloat.infinity
                for x in xs.sorted() {
                    for y in ys.sorted() {
                        let distance = hypot(x - preferred.x, y - preferred.y)
                        guard distance < bestDistance else { continue }
                        let candidate = NSRect(origin: NSPoint(x: x, y: y), size: size)
                        guard obstacles.allSatisfy({ $0.intersection(candidate).isEmpty }) else { continue }
                        best = candidate.origin
                        bestDistance = distance
                    }
                }
                if let best { return best }
            }
        }
        return nil
    }

    func finishDragActivation() {
        for id in Array(automaticShelves) {
            if windows[id]?.receivingDrag == true { continue }
            automaticShelves.remove(id)
            guard let window = windows[id], store?.shelf(id)?.items.isEmpty == true, !window.receivedDrop else { continue }
            window.dismissAnimated()
        }
    }
    private var active = false
    private var performedStartupCleanup = false
    private var lastX: CGFloat?
    private var direction: CGFloat = 0
    private var turns: [TimeInterval] = []
    private var activatedThisDrag = false
    private var dragSourceApp: String?
    private var idleDragPasteboardChange = NSPasteboard(name: .drag).changeCount
    private var notchTarget: ShelfNotchTarget?
    private var refreshTick = 0
    private var appearance: NSAppearance?
    func applyAppearance(_ value: String) {
        appearance = value == "dark" ? NSAppearance(named: .darkAqua) : value == "light" ? NSAppearance(named: .aqua) : nil
        windows.values.forEach { $0.appearance = appearance }
    }
    static let menuID = "keylane.drop-shelf"
    static let marker = NSPasteboard.PasteboardType("org.keylane.drop-shelf.item")
    static let imageTypes: [(NSPasteboard.PasteboardType, String)] = [(.png, "png"), (.tiff, "tiff"), (.init("public.jpeg"), "jpg"), (.init("com.compuserve.gif"), "gif"), (.init("public.heic"), "heic")]
    static let types: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .string] + imageTypes.map(\.0) + NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) }

    init(directory: URL? = nil, preferences: UserDefaults = .standard) {
        self.preferences = preferences
        screenshotGroupingSeconds = Self.savedGroupingSeconds(in: preferences, key: "dropShelf.screenshotGroupingSeconds")
        downloadGroupingSeconds = Self.savedGroupingSeconds(in: preferences, key: "dropShelf.downloadGroupingSeconds")
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Keylane/DropShelves", isDirectory: true)
        copyByDefault = preferences.bool(forKey: "dropShelf.copy")
        keepOpen = preferences.bool(forKey: "dropShelf.keepOpen")
        shakeEnabled = (preferences.object(forKey: "dropShelf.shake") as? Bool) ?? true
        shakeSensitivity = ShelfShakeSensitivity(rawValue: preferences.string(forKey: "dropShelf.shakeSensitivity") ?? "") ?? .standard
        keyActivation = (preferences.object(forKey: "dropShelf.keyActivation") as? Bool) ?? false
        activationKey = ShelfActivationKey(rawValue: preferences.string(forKey: "dropShelf.activationKey") ?? "") ?? .command
        dropToNotch = preferences.bool(forKey: "dropShelf.notch")
        notchHighlight = ShelfNotchHighlight(rawValue: preferences.string(forKey: "dropShelf.notchHighlight") ?? "") ?? .hover
        defaultPosition = ShelfDefaultPosition(rawValue: preferences.string(forKey: "dropShelf.defaultPosition") ?? "") ?? .topLeft
        addBehavior = ShelfAddBehavior(rawValue: preferences.string(forKey: "dropShelf.addBehavior") ?? "") ?? .newWindow
        ignoredApps = (preferences.dictionary(forKey: "dropShelf.ignoredApps") as? [String: String]) ?? [:]
    }
    private static func savedGroupingSeconds(in preferences: UserDefaults, key: String) -> Int {
        guard let seconds = preferences.object(forKey: key) as? Int, groupingSecondsRange.contains(seconds) else { return 60 }
        return seconds
    }

    func start(registry: MenuBarRegistry) {
        guard !active else { return }
        do {
            store = try DropShelfStore(directory: directory)
            store?.didChange = { [weak self] in self?.refreshManagement() }
            refreshManagement()
            if !performedStartupCleanup { try store?.collectUnusedAssets(); performedStartupCleanup = true }
        } catch { self.error = error.localizedDescription; return }
        active = true; self.registry = registry
        registry.register(id: Self.menuID, owner: "keylane.drop-shelf", title: "暂存架", defaultVisible: true,
                          presentation: .init(symbol: "tray", toolTip: "拖入内容创建暂存架")) { [weak self] in self?.menu() ?? [] }
        registry.setDropHandler(id: Self.menuID, types: Self.types) { [weak self] board in
            self?.addContents(board, dragging: true) ?? false
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in self?.tick() }
    }
    func stop() {
        active = false; timer?.invalidate(); timer = nil
        notchTarget?.hide(); notchTarget = nil
        endManagement()
        launcherHidden()
        for window in Array(windows.values) { window.close() }
        windows.removeAll()
        incomingGroups.removeAll()
        syncDisplayedShelves()
        registry?.unregister(owner: "keylane.drop-shelf"); registry = nil
        // Keep the store until promise callbacks finish; old windows revoke their import batches.
    }
    @discardableResult func create(activate: Bool = true, origin: NSPoint? = nil, dragEntry: Bool = false) -> DropShelfWindow? {
        guard active, let store else { return nil }
        do { let id = try store.create(); return reveal(id, activate: activate, origin: origin, dragEntry: dragEntry) }
        catch { report(error); return nil }
    }
    @discardableResult func reveal(_ id: UUID, activate: Bool = true, origin: NSPoint? = nil, dragEntry: Bool = false,
                                  showDuration: TimeInterval = FloatingWindowVisibility.defaultShowDuration) -> DropShelfWindow? {
        guard active, let store, store.shelf(id) != nil else { return nil }
        let window: DropShelfWindow
        if let existing = windows[id] { window = existing }
        else {
            window = DropShelfWindow(id: id, store: store, controller: self, dragEntry: dragEntry)
            windows[id] = window
            window.appearance = appearance
            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
            if let origin { window.setFrameOrigin(origin) }
            else if let frame = screen?.visibleFrame {
                window.setFrameOrigin(defaultPosition.origin(size: window.frame.size, in: frame, mouse: mouse))
            }
        }
        window.refresh()
        window.presentAnimated(duration: showDuration)
        syncDisplayedShelves()
        recordUse(id)
        if activate { window.dropOverlay.restoreDockedShelf(animated: false); window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); window.focusContents() }
        return window
    }
    func closed(_ window: DropShelfWindow) {
        automaticShelves.remove(window.shelfID)
        incomingGroups = incomingGroups.filter { $0.value.shelfID != window.shelfID }
        guard windows.removeValue(forKey: window.shelfID) != nil else { return }
        syncDisplayedShelves()
        do { try store?.trimHistory(keeping: Set(windows.keys)) } catch { report(error) }
    }
    @discardableResult
    func addAutomaticFiles(_ urls: [URL], source: AutomaticSource,
                           now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard active, let store, !urls.isEmpty else { return false }
        let timeout = TimeInterval(source == .screenshot ? screenshotGroupingSeconds : downloadGroupingSeconds)
        let current = incomingGroups[source].flatMap { group -> UUID? in
            guard now >= group.lastImport, now - group.lastImport <= timeout,
                  store.shelf(group.shelfID) != nil, windows[group.shelfID]?.ignoresMouseEvents != true else { return nil }
            return group.shelfID
        }
        let id: UUID
        do { id = try current ?? store.create() }
        catch { report(error); return false }

        var delivered = false
        var added = false
        for url in urls {
            do {
                if try store.addFile(url, to: id) { added = true }
                delivered = true
            } catch { report(error) }
        }
        guard delivered else {
            if current == nil {
                do { try store.deleteShelf(id) } catch { report(error) }
            }
            return false
        }
        guard added else { return true }
        incomingGroups[source] = (id, now)
        if let window = windows[id] {
            window.refresh()
        } else if let origin = availableDefaultShelfOrigin() {
            reveal(id, activate: false, origin: origin)
        } else {
            // With no free window position, retain the import in recent history.
            do { try store.trimHistory(keeping: Set(windows.keys)) } catch { report(error) }
        }
        return true
    }

    /// Shared integration entry: use a private pasteboard and existing receiving/bookmark logic.
    /// Never replaces the user's clipboard or enables a disabled module.
    @discardableResult func addFiles(_ urls: [URL]) -> Bool {
        guard active, !urls.isEmpty else { return false }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        guard board.writeObjects(urls.map { $0 as NSURL }) else { return false }
        return addContents(board, dragging: false, activate: false)
    }
    func clipboardShelf() { _ = addContents(.general, dragging: false) }
    @discardableResult func addContents(_ board: NSPasteboard, dragging: Bool, activate: Bool = true) -> Bool {
        let existing = addBehavior == .existingWindow ? NSApp.orderedWindows.compactMap { $0 as? DropShelfWindow }
            .first { $0.controller === self && $0.isVisible && !$0.isMiniaturized && !$0.showsDragEntry } : nil
        guard let window = existing ?? (dragging ? createForDrag(nearPointer: false) : create(activate: activate)) else { return false }
        let accepted = window.receive(board, isDrag: dragging)
        if accepted, existing != nil { _ = reveal(window.shelfID, activate: activate && !dragging) }
        if !accepted, dragging, existing == nil { window.close() }
        return accepted
    }
    func selectShelf() {
        if let window = windows.values.sorted(by: { $0.shelfID.uuidString < $1.shelfID.uuidString }).first { _ = reveal(window.shelfID) }
        else if let id = store?.shelves.first?.id { _ = reveal(id) }
        else { create() }
    }
    func report(_ failure: Error) { error = failure.localizedDescription }
    private func menu() -> [MenuBarCommand] {
        var commands: [MenuBarCommand] = [
            .init(title: "管理暂存架", symbol: "tray.full", action: { [weak self] in self?.openManager?() }),
            .init(title: "新建暂存架", symbol: "plus", action: { [weak self] in self?.create() }),
            .init(title: "从剪贴板创建", symbol: "doc.on.clipboard", action: { [weak self] in self?.clipboardShelf() })
        ]
        if !error.isEmpty { commands.append(.init(title: error, enabled: false)) }
        let shelves = store?.shelves ?? []
        for shelf in shelves.filter(\.pinned) { commands.append(menuItem(shelf)) }
        let recent = shelves.filter { !$0.pinned && !$0.items.isEmpty }.prefix(10).map(menuItem)
        if !recent.isEmpty { commands.append(.init(title: "最近的暂存架", symbol: "clock", children: recent)) }
        commands.append(.init(title: "关闭所有暂存架", enabled: !windows.isEmpty, action: { [weak self] in
            for window in Array(self?.windows.values ?? Dictionary<UUID, DropShelfWindow>().values) { window.close() }
        }))
        return commands
    }
    private func menuItem(_ shelf: DropShelfStore.Shelf) -> MenuBarCommand {
        .init(title: "\(shelf.title) · \(shelf.items.count) 项", symbol: shelf.pinned ? "pin" : "tray", action: { [weak self] in self?.reveal(shelf.id) })
    }
    private func updateDragOperations() { windows.values.forEach { $0.updateDragOperations() } }
    private func tick() {
        refreshTick += 1
        if refreshTick % 40 == 0 { windows.values.forEach { $0.refreshFiles() } }
        let board = NSPasteboard(name: .drag)
        guard NSEvent.pressedMouseButtons & 1 != 0 else {
            idleDragPasteboardChange = board.changeCount
            finishDragActivation()
            if notchTarget?.receiving != true { notchTarget?.hide() }
            lastX = nil; direction = 0; turns = []; activatedThisDrag = false; dragSourceApp = nil
            return
        }
        guard board.changeCount != idleDragPasteboardChange,
              board.types?.contains(where: { Self.types.contains($0) }) == true,
              board.data(forType: Self.marker) == nil else { notchTarget?.hide(); return }
        if dragSourceApp == nil { dragSourceApp = NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
        guard dragSourceApp.map({ ignoredApps[$0] == nil }) ?? true else { notchTarget?.hide(); return }
        let mouse = NSEvent.mouseLocation
        updateNotchTarget(at: mouse)
        guard !activatedThisDrag else { return }
        if keyActivation, activationKey.matches(NSEvent.modifierFlags) {
            activatedThisDrag = createForDrag() != nil
            return
        }
        guard shakeEnabled else { return }
        let x = mouse.x
        defer { lastX = x }
        guard let lastX, abs(x - lastX) > shakeSensitivity.distance else { return }
        let next: CGFloat = x > lastX ? 1 : -1
        let now = ProcessInfo.processInfo.systemUptime
        turns = turns.filter { now - $0 < 0.8 }
        if direction != 0 && next != direction { turns.append(now) }
        direction = next
        if turns.count >= shakeSensitivity.reversals { activatedThisDrag = createForDrag() != nil }
    }

    private func updateNotchTarget(at mouse: NSPoint) {
        guard dropToNotch,
              let region = NSScreen.screens.compactMap(ShelfNotchTarget.region).first(where: { $0.insetBy(dx: -18, dy: -26).contains(mouse) }) else {
            notchTarget?.hide()
            return
        }
        if notchTarget == nil {
            notchTarget = ShelfNotchTarget { [weak self] board in
                self?.addContents(board, dragging: true) ?? false
            }
        }
        notchTarget?.show(in: region, highlight: notchHighlight)
    }

}

/// Separate the revocable import transaction from AppKit's drag-callback-only receiver.
/// Tests use controlled providers, never pretend a named clipboard is a physical drag.
protocol DropShelfReceiving {
    var expectedCount: Int { get }
    var names: [String] { get }
    func receive(at destination: URL, queue: OperationQueue, reader: @escaping (URL, Error?) -> Void)
}
private struct DropShelfNativePromise: DropShelfReceiving {
    let receiver: NSFilePromiseReceiver
    var expectedCount: Int { receiver.fileTypes.count }
    var names: [String] { receiver.fileNames }
    func receive(at destination: URL, queue: OperationQueue, reader: @escaping (URL, Error?) -> Void) {
        receiver.receivePromisedFiles(atDestination: destination, options: [:], operationQueue: queue, reader: reader)
    }
}

/// Each batch has one shared receiver destination and private staging, plus a revocable token. Cancellation does not
/// assume another app has stopped writing; late results are ignored and cleaned after completion.
final class DropShelfImport {
    let id = UUID()
    let directory: URL
    let stagingDirectory: URL
    let queue = OperationQueue()
    var valid = true
    var remaining: Int
    var results: [Int: [(URL, Error?)]] = [:]
    init(root: URL, count: Int) throws {
        directory = root.appendingPathComponent("Incoming", isDirectory: true).appendingPathComponent(id.uuidString, isDirectory: true)
        stagingDirectory = root.appendingPathComponent("Incoming", isDirectory: true).appendingPathComponent(id.uuidString + "-staged", isDirectory: true)
        remaining = count
        queue.maxConcurrentOperationCount = 1
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    func finished() {
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.removeItem(at: stagingDirectory)
    }
    private func validate(_ url: URL) throws {
        guard url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(directory.resolvingSymlinksInPath().standardizedFileURL.path + "/"),
              (try url.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else { throw DropShelfStore.Failure.invalidAsset }
    }
    func capture(_ url: URL) throws -> URL {
        try validate(url)
        let parent = stagingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let target = parent.appendingPathComponent(url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: target)
        return target
    }

}

final class DropShelfTable: NSTableView {
    var shortcut: ((NSEvent) -> Bool)?
    override func keyDown(with event: NSEvent) {
        if shortcut?(event) != true { super.keyDown(with: event) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), shortcut?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

final class DropShelfWindow: NSPanel, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSDraggingDestination {
    static let compactSize = NSSize(width: 210, height: 210)
    let shelfID: UUID
    let store: DropShelfStore
    weak var controller: DropShelfController?
    let table = DropShelfTable()
    private let gridTable = DropShelfTable()
    private static let gridThumbnailQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 2
        return queue
    }()
    private static let gridThumbnails = ResourceCache<NSString, NSImage>(.shelf)
    private let gridPreviews = NSMapTable<NSUUID, DropShelfPreview>.strongToWeakObjects()
    private let contentScroll = NSScrollView()
    private let closeControl = DropShelfHoverButton()
    private let expandedTitle = NSTextField(labelWithString: "")
    private let sortControl = DropShelfHoverButton()
    private let viewControl = NSView()
    private let gridButton = DropShelfHoverButton()
    private let listButton = DropShelfHoverButton()
    private var gridMode = true
    private var sortMode = 0
    private let capsule = NSStackView()
    private let feedbackLabel = NSTextField(wrappingLabelWithString: "")
    private var feedbackFailed = false
    private let loadingView = DropShelfLoadingView(frame: .zero)
    private var batches: [UUID: DropShelfImport] = [:]
    private var pendingImportFailures: [String] = []
    private var rows: [DropShelfStore.Item] = []
    private var fileTransferInProgress: DropShelfFileTransfer.Operation?
    var presentFileActions: ([URL], String, AnyObject, FilePresentationOwner) -> Void = { urls, page, access, owner in
        FileActionsWindow.shared.show(urls, page: page, retaining: access, owner: owner)
    }
    var openFileURL: (URL, @escaping (Error?) -> Void) -> Void = { url, completion in
        NSWorkspace.shared.open(url, configuration: .init()) { _, error in completion(error) }
    }
    private var heldAccess: [URL] = []
    private var isDraggingItems = false
    private(set) var receivedDrop = false
    private(set) var receivingDrag = false
    private var receivedSequence: Int?
    private var refreshInProgress = false
    private enum ReorderResult { case saved, failed }
    private var reorderResult: ReorderResult?
    private struct FileVersion: Equatable {
        let modified: Date?
        let size: Int64?
        init(_ attributes: [FileAttributeKey: Any]) {
            modified = attributes[.modificationDate] as? Date
            size = (attributes[.size] as? NSNumber)?.int64Value
        }
    }
    private var fileVersions: [UUID: FileVersion] = [:]
    var keepVisibleAfterDrop = false
    private let shelfChrome = NSStackView()
    private let entryPrompt = NSTextField(labelWithString: "放置你的内容项")
    private(set) var showsDragEntry: Bool
    private let preview = DropShelfPreview(frame: .zero)
    let dropOverlay = DropShelfCaptureOverlay(frame: .zero)
    private let filename = NSButton(title: "暂存架", target: nil, action: nil)
    private let disclosure = DropShelfHoverButton()
    private let sortChrome = NSView()
    private let details = NSStackView()
    private var expanded = false
    private var resizeTimer: Timer?
    private lazy var visibility = FloatingWindowVisibility(window: self)
    private var outsideMonitors: [Any] = []
    private var detailWidth: NSLayoutConstraint?
    private let compactThumbnails = DropShelfThumbnails()
    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard contentView?.bounds.contains(sender.draggingLocation) == true else { dropOverlay.draggingExited(sender); return [] }
        return dropOverlay.draggingEntered(sender)
    }
    func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }
    func draggingExited(_ sender: NSDraggingInfo?) { dropOverlay.draggingExited(sender) }
    func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { dropOverlay.prepareForDragOperation(sender) }
    func performDragOperation(_ sender: NSDraggingInfo) -> Bool { dropOverlay.performDragOperation(sender) }
    func concludeDragOperation(_ sender: NSDraggingInfo?) { dropOverlay.concludeDragOperation(sender) }
    func draggingEnded(_ sender: NSDraggingInfo) { dropOverlay.draggingEnded(sender) }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), key(event) { return true }
        return super.performKeyEquivalent(with: event)
    }
    override var canBecomeKey: Bool { true }
    init(id: UUID, store: DropShelfStore, controller: DropShelfController, dragEntry: Bool = false) {
        showsDragEntry = dragEntry
        shelfID = id; self.store = store; self.controller = controller
        super.init(contentRect: NSRect(origin: .zero, size: Self.compactSize), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // Child controls (including the filename capsule) are not registered destinations.
        // Register the window as the fallback for the entire card, not only its preview.
        registerForDraggedTypes(DropShelfController.types)
        title = "Keylane · 暂存架"; isReleasedWhenClosed = false; delegate = self
        level = FloatingWindowVisibility.panelLevel; collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false; isMovableByWindowBackground = true
        isOpaque = false; backgroundColor = .clear; hasShadow = true
        titlebarAppearsTransparent = true; titleVisibility = .hidden
        let effect = LauncherGlassView(frame: NSRect(origin: .zero, size: frame.size))
        let card = NSView(frame: effect.bounds)
        card.autoresizingMask = [.width, .height]
        effect.contentView = card
        contentView = effect
        let surface = NSView(frame: card.bounds)
        surface.autoresizingMask = [.width, .height]
        card.addSubview(surface)
        dropOverlay.frame = card.bounds; dropOverlay.autoresizingMask = [.width, .height]
        dropOverlay.underlying = surface
        dropOverlay.willMoveShelf = { [weak self] in
            guard let self, self.resizeTimer != nil else { return }
            self.resizeCard()
        }
        dropOverlay.backgroundClick = { [weak self] point in
            guard let self, self.expanded, self.gridMode else { return }
            let clip = self.contentScroll.contentView
            if clip.bounds.contains(clip.convert(point, from: nil)) { self.table.deselectAll(nil) }
        }
        dropOverlay.receive = { [weak self] in self?.receive($0, isDrag: true) ?? false }
        dropOverlay.landingCenter = { [weak self] in
            guard let self else { return .zero }
            if !self.showsDragEntry && !self.expanded, !self.preview.imageView.bounds.isEmpty {
                let bounds = self.preview.imageView.bounds
                return self.preview.imageView.convert(NSPoint(x: bounds.midX, y: bounds.midY), to: self.dropOverlay)
            }
            return NSPoint(x: self.dropOverlay.bounds.midX, y: self.dropOverlay.bounds.midY)
        }
        dropOverlay.landingDidFinish = { [weak self] in self?.finishDragEntryIfReady() }
        dropOverlay.dragActivity = { [weak self] active in
            guard let self else { return }
            self.receivingDrag = active
            self.dropOverlay.setEntryHighlight(self.showsDragEntry && active)
        }
        dropOverlay.contextMenuAt = { [weak self] in self?.fileContextMenu(at: $0) }
        dropOverlay.setAccessibilityElement(false)
        card.addSubview(dropOverlay, positioned: .above, relativeTo: surface)
        let closeChrome = configureRound(closeControl, symbol: "xmark", label: "关闭暂存架", action: #selector(closeShelf))
        let disclosureChrome = configureRound(disclosure, symbol: "chevron.down", label: "展开暂存内容", action: #selector(disclosureAction))
        let spacer = NSView()
        configureRound(sortControl, in: sortChrome, symbol: "arrow.up.arrow.down", label: "排序", action: #selector(showSortMenu))
        expandedTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        configureViewControl()
        expandedTitle.isHidden = true; sortChrome.isHidden = true; viewControl.isHidden = true
        let top = NSStackView(views: [closeChrome, expandedTitle, spacer, disclosureChrome, sortChrome, viewControl]); top.spacing = 6
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        filename.cell = DropShelfCapsuleCell(textCell: "暂存架")
        filename.target = self; filename.action = #selector(toggleDetails); filename.isBordered = false
        filename.font = .systemFont(ofSize: 12, weight: .medium); filename.lineBreakMode = .byTruncatingMiddle
        filename.wantsLayer = true; filename.layer?.cornerRadius = 14
        filename.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        filename.setAccessibilityLabel("展开暂存内容")
        preview.itemContextMenu = { [weak self] in
            guard let self else { return nil }
            if self.rows.count > 1 {
                let menu = NSMenu()
                let expand = NSMenuItem(title: "展开暂存内容", action: #selector(toggleDetails), keyEquivalent: "")
                expand.target = self
                menu.addItem(expand)
                let hasSelection = !self.table.selectedRowIndexes.isEmpty
                let targets = self.selectedItems
                if self.allFileBacked(targets) {
                    let actions = NSMenu()
                    actions.title = hasSelection ? "所选文件操作" : "整架文件操作"
                    self.addFileUtilityActions(to: actions, items: targets)
                    self.addFileShareAction(to: actions, items: targets)
                    actions.addItem(.separator())
                    self.addFileTransferActions(to: actions, items: targets)
                    menu.addItem(.separator())
                    let entry = NSMenuItem(title: actions.title, action: nil, keyEquivalent: "")
                    menu.addItem(entry)
                    menu.setSubmenu(actions, for: entry)
                }
                return menu
            }
            return self.rows.first.map { self.fileContextMenu(for: $0) }
        }
        preview.doubleClicked = { [weak self] in
            guard let self else { return }
            if self.rows.count > 1 { self.toggleDetails() }
            else if let item = self.rows.first { self.openFileItem(item.id) }
        }
        preview.begin = { [weak self] in self?.beginCompactDrag($0) ?? [] }
        preview.ended = { [weak self] in self?.finishDrag($0) }
        preview.operations = { [weak controller] in controller?.copyByDefault == true ? .copy : [.copy, .move] }
        preview.shortcut = { [weak self] in self?.key($0) ?? false }
        let scroll = contentScroll; scroll.hasVerticalScroller = true; scroll.drawsBackground = false
        let column = NSTableColumn(identifier: .init("content")); column.title = "内容"; column.resizingMask = .autoresizingMask; table.addTableColumn(column); table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.autoresizingMask = [.width]
        table.headerView = nil; table.rowHeight = 35; table.style = .fullWidth; table.backgroundColor = .clear
        table.allowsMultipleSelection = true; table.dataSource = self; table.delegate = self
        table.target = self; table.doubleAction = #selector(openClickedListItem(_:))
        table.registerForDraggedTypes(DropShelfController.types + [DropShelfController.marker])
        table.setAccessibilityLabel("暂存内容，可拖出到其他应用")
        table.shortcut = { [weak self] event in self?.key(event) ?? false }
        let gridColumn = NSTableColumn(identifier: .init("grid")); gridColumn.resizingMask = .autoresizingMask; gridTable.addTableColumn(gridColumn); gridTable.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        gridTable.autoresizingMask = [.width]
        gridTable.headerView = nil; gridTable.rowHeight = 132; gridTable.backgroundColor = .clear
        gridTable.style = .fullWidth; gridTable.selectionHighlightStyle = .none
        gridTable.dataSource = self; gridTable.delegate = self
        gridTable.registerForDraggedTypes(DropShelfController.types)
        gridTable.shortcut = { [weak self] in self?.key($0) ?? false }
        gridTable.setAccessibilityLabel("暂存内容网格")
        scroll.documentView = gridTable
        feedbackLabel.font = .systemFont(ofSize: 11)
        feedbackLabel.textColor = .systemRed
        feedbackLabel.alignment = .center
        feedbackLabel.maximumNumberOfLines = 2
        feedbackLabel.lineBreakMode = .byTruncatingTail
        details.orientation = .vertical; details.alignment = .leading; details.spacing = 10
        details.addArrangedSubview(scroll)
        details.isHidden = true
        for view in [NSView(), filename, NSView()] { capsule.addArrangedSubview(view) }; capsule.distribution = .equalCentering
        let stack = shelfChrome
        for view in [top, preview, capsule, details, feedbackLabel] { stack.addArrangedSubview(view) }
        stack.isHidden = dragEntry
        stack.wantsLayer = true
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 8
        surface.addSubview(stack); stack.translatesAutoresizingMaskIntoConstraints = false
        let grabber = NSView(); grabber.wantsLayer = true; grabber.layer?.cornerRadius = 2
        grabber.layer?.backgroundColor = NSColor.tertiaryLabelColor.cgColor
        surface.addSubview(grabber); grabber.translatesAutoresizingMaskIntoConstraints = false
        entryPrompt.isHidden = !dragEntry
        entryPrompt.wantsLayer = true
        entryPrompt.font = .systemFont(ofSize: 15, weight: .semibold)
        entryPrompt.textColor = .secondaryLabelColor
        entryPrompt.alignment = .center
        entryPrompt.lineBreakMode = .byTruncatingTail
        surface.addSubview(entryPrompt)
        entryPrompt.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(loadingView)
        loadingView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            loadingView.centerXAnchor.constraint(equalTo: surface.centerXAnchor),
            loadingView.centerYAnchor.constraint(equalTo: surface.centerYAnchor),
            loadingView.widthAnchor.constraint(equalToConstant: 88),
            loadingView.heightAnchor.constraint(equalToConstant: 88)
        ])
        NSLayoutConstraint.activate([
            entryPrompt.centerXAnchor.constraint(equalTo: surface.centerXAnchor),
            entryPrompt.centerYAnchor.constraint(equalTo: surface.centerYAnchor),
            entryPrompt.widthAnchor.constraint(lessThanOrEqualTo: surface.widthAnchor, constant: -24)
        ])
        NSLayoutConstraint.activate([grabber.centerXAnchor.constraint(equalTo: surface.centerXAnchor), grabber.topAnchor.constraint(equalTo: surface.topAnchor, constant: 5), grabber.widthAnchor.constraint(equalToConstant: 36), grabber.heightAnchor.constraint(equalToConstant: 4)])
        for view in [top, preview, capsule, feedbackLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        details.translatesAutoresizingMaskIntoConstraints = false
        detailWidth = details.widthAnchor.constraint(equalTo: stack.widthAnchor)
        for view in details.arrangedSubviews {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.widthAnchor.constraint(equalTo: details.widthAnchor).isActive = true
        }
        feedbackLabel.isHidden = true
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 7),
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -7),
            stack.topAnchor.constraint(equalTo: surface.topAnchor, constant: 7),
            stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -10),
            top.heightAnchor.constraint(equalToConstant: 32),
            preview.heightAnchor.constraint(greaterThanOrEqualToConstant: 100),
            filename.heightAnchor.constraint(equalToConstant: 28),
            filename.widthAnchor.constraint(lessThanOrEqualToConstant: 150),
            filename.widthAnchor.constraint(greaterThanOrEqualToConstant: 80),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 155)
        ])
        updateDragOperations(); refresh()
    }
    func updateDragOperations() {
        let operations: NSDragOperation = controller?.copyByDefault == true ? .copy : [.copy, .move]
        table.setDraggingSourceOperationMask(operations, forLocal: false)
        table.setDraggingSourceOperationMask(operations, forLocal: true)
    }
    private func displayRows() -> [DropShelfStore.Item] {
        var values = store.shelf(shelfID)?.items ?? []
        if sortMode == 1 { values.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending } }
        if sortMode == 2 { values.sort { $0.kind.rawValue < $1.kind.rawValue } }
        return values
    }

    func refresh() {
        let selected = Set(table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil })
        rows = displayRows()
        let ids = Set(rows.map(\.id))
        fileVersions = fileVersions.filter { ids.contains($0.key) }
        // Seed only new references so polling knows whether their first check changed anything.
        for item in rows where fileVersions[item.id] == nil && (item.kind == .file || item.asset != nil) {
            guard let url = try? store.resolve(item) else { continue }
            let access = DropShelfFileAccess(url)
            withExtendedLifetime(access) {
                if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) {
                    fileVersions[item.id] = FileVersion(attributes)
                }
            }
        }
        table.reloadData(); gridTable.reloadData()
        table.selectRowIndexes(IndexSet(rows.indices.filter { selected.contains(rows[$0].id) }), byExtendingSelection: false)
        updateCompactPreview()
        expandedTitle.stringValue = contentTitle
        finishDragEntryIfReady()
        updateReceivingAppearance()
    }

    private func finishDragEntryIfReady() {
        guard showsDragEntry, !rows.isEmpty || !batches.isEmpty, !dropOverlay.waitsForNativeLanding else { return }
        showsDragEntry = false
        dropOverlay.setEntryHighlight(false)
        shelfChrome.isHidden = false
        updateReceivingAppearance()
        guard isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            entryPrompt.isHidden = true
            return
        }
        shelfChrome.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.36
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            self.shelfChrome.animator().alphaValue = 1
            self.entryPrompt.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            self?.entryPrompt.isHidden = true
        }
    }
    @discardableResult
    private func configureRound(_ button: DropShelfHoverButton, in chrome: NSView = NSView(), symbol: String, label: String, action: Selector) -> NSView {
        let diameter: CGFloat = 32
        let bounds = NSRect(x: 0, y: 0, width: diameter, height: diameter)
        chrome.frame.size = bounds.size
        chrome.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            chrome.widthAnchor.constraint(equalToConstant: diameter),
            chrome.heightAnchor.constraint(equalToConstant: diameter)
        ])
        addControlGlass(to: chrome, bounds: bounds, cornerRadius: diameter / 2)

        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.imagePosition = .imageOnly; button.title = ""; button.isBordered = false
        button.target = self; button.action = action
        button.contentTintColor = .labelColor; button.toolTip = label; button.setAccessibilityLabel(label)
        button.frame = bounds
        button.autoresizingMask = [.width, .height]
        button.wantsLayer = true; button.layer?.cornerRadius = diameter / 2
        chrome.addSubview(button)
        return chrome
    }
    private func addControlGlass(to view: NSView, bounds: NSRect, cornerRadius: CGFloat) {
        let background = NSHostingView(rootView: Color.clear
            .frame(width: bounds.width, height: bounds.height)
            .modifier(LauncherMenuSurface(open: false, cornerRadius: cornerRadius))
            .accessibilityHidden(true))
        background.frame = bounds
        background.autoresizingMask = [.width, .height]
        view.addSubview(background)
    }

    private func configureViewControl() {
        let bounds = NSRect(x: 0, y: 0, width: 60, height: 32)
        viewControl.frame.size = bounds.size
        viewControl.translatesAutoresizingMaskIntoConstraints = false
        viewControl.widthAnchor.constraint(equalToConstant: bounds.width).isActive = true
        viewControl.heightAnchor.constraint(equalToConstant: bounds.height).isActive = true
        addControlGlass(to: viewControl, bounds: bounds, cornerRadius: 16)
        for (index, button) in [gridButton, listButton].enumerated() {
            let label = index == 0 ? "网格" : "列表"
            button.image = NSImage(systemSymbolName: index == 0 ? "square.grid.2x2" : "list.bullet", accessibilityDescription: label)
            button.imagePosition = .imageOnly; button.isBordered = false
            button.toolTip = label; button.setAccessibilityLabel(label)
            button.setButtonType(.pushOnPushOff)
            button.title = ""
            button.contentTintColor = .labelColor
            button.target = self; button.action = #selector(changeViewMode(_:))
            button.frame = NSRect(x: 3 + index * 28, y: 3, width: 26, height: 26)
            button.wantsLayer = true; button.layer?.cornerRadius = 13
            viewControl.addSubview(button)
        }
        updateViewControlSelection()
    }

    private func updateViewControlSelection() {
        for (button, selected) in [(gridButton, gridMode), (listButton, !gridMode)] {
            button.state = selected ? .on : .off
            button.showsSelection = selected
        }
    }

    func presentAnimated(duration: TimeInterval) { visibility.show(duration: duration) }
    func dismissAnimated() {
        visibility.hide { [weak self] in self?.close() }
    }

    @objc private func closeShelf() { if expanded { toggleDetails() } else { dismissAnimated() } }
    @objc func toggleDetails() {
        guard !showsDragEntry else { return }
        expanded.toggle(); details.isHidden = !expanded; detailWidth?.isActive = expanded
        preview.isHidden = expanded
        updateReceivingAppearance()
        expandedTitle.isHidden = !expanded; sortChrome.isHidden = !expanded; viewControl.isHidden = !expanded
        closeControl.image = NSImage(systemSymbolName: expanded ? "chevron.backward" : "xmark", accessibilityDescription: nil)
        closeControl.setAccessibilityLabel(expanded ? "返回收起的暂存架" : "关闭暂存架")
        closeControl.toolTip = expanded ? "返回收起的暂存架" : "关闭暂存架"
        disclosure.image = NSImage(systemSymbolName: expanded ? "slider.horizontal.3" : "chevron.down", accessibilityDescription: expanded ? "暂存架设置" : "展开暂存内容")
        disclosure.setAccessibilityLabel(expanded ? "暂存架设置" : "展开暂存内容")
        disclosure.toolTip = expanded ? "暂存架设置" : "展开暂存内容"
        updateOutsideMonitors()
        resizeCard(animated: true)
        makeFirstResponder(expanded ? table : preview)
    }
    func focusContents() { makeFirstResponder(expanded ? table : preview) }
    private func updateOutsideMonitors() {
        outsideMonitors.forEach(NSEvent.removeMonitor); outsideMonitors.removeAll()
        guard expanded else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.collapseIfOutside(at: NSEvent.mouseLocation)
            return event
        }) { outsideMonitors.append(monitor) }
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            self?.collapseIfOutside(at: NSEvent.mouseLocation)
        }) { outsideMonitors.append(monitor) }
    }
    func collapseIfOutside(at point: NSPoint) {
        guard expanded, isVisible, attachedSheet == nil, !frame.contains(point) else { return }
        toggleDetails()
    }
    private func resizeCard(animated: Bool = false) {
        resizeTimer?.invalidate(); resizeTimer = nil
        let size = expanded ? NSSize(width: 420, height: 320) : Self.compactSize
        let start = frame
        let center = NSPoint(x: start.midX, y: start.midY)
        var target = NSRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
        if let dock = dropOverlay.dock {
            setFrame(dock.frame(for: target), display: true)
            return
        }
        if let area = screen?.visibleFrame {
            target.origin.x = max(area.minX, min(target.minX, area.maxX - target.width))
            target.origin.y = max(area.minY, min(target.minY, area.maxY - target.height))
        }
        guard animated, isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            setFrame(target, display: true); return
        }
        let began = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let progress = min(1, (ProcessInfo.processInfo.systemUptime - began) / 0.22)
            let eased = 1 - pow(1 - progress, 3)
            let width = start.width + (size.width - start.width) * eased
            let height = start.height + (size.height - start.height) * eased
            let x = start.minX + (target.minX - start.minX) * eased
            let y = start.minY + (target.minY - start.minY) * eased
            self.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
            if progress == 1 { timer.invalidate(); self.resizeTimer = nil }
        }
        resizeTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    private func updateCompactPreview() {
        filename.title = rows.isEmpty ? "暂存架" : rows.count == 1 ? rows[0].title : contentTitle
        filename.image = rows.isEmpty ? nil : NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
        filename.imagePosition = .imageTrailing
        filename.toolTip = rows.map(\.title).joined(separator: "\n")
        compactThumbnails.update(items: rows, store: store, scale: backingScaleFactor, imagesChanged: { [weak self] in
            self?.preview.setImages($0)
        }, failed: { [weak self] in self?.message($0.localizedDescription, failed: true) })
    }
    private func beginCompactDrag(_ event: NSEvent) -> [NSDraggingItem] {
        var items: [NSDraggingItem] = []
        do {
            for (index, item) in rows.enumerated() {
                let drag = NSDraggingItem(pasteboardWriter: try writer(item))
                let point = preview.convert(event.locationInWindow, from: nil)
                drag.setDraggingFrame(NSRect(x: point.x - 35 + CGFloat(index % 4) * 3, y: point.y - 30, width: 70, height: 60), contents: preview.imageView.image)
                items.append(drag)
            }
            isDraggingItems = !items.isEmpty
            if !items.isEmpty { dropOverlay.isHidden = true }
        } catch { releaseAccess(); message(error.localizedDescription, failed: true); return [] }
        return items
    }
    private func gridRow(_ row: Int) -> NSView {
        let stack = NSStackView(); stack.orientation = .horizontal; stack.alignment = .top; stack.spacing = 8; stack.distribution = .fillEqually
        for index in (row * 3)..<min(row * 3 + 3, gridItemCount) {
            if index == rows.count {
                stack.addArrangedSubview(gridFinderTile())
                continue
            }
            let item = rows[index]
            let icon = DropShelfPreview(frame: NSRect(x: 0, y: 0, width: 110, height: 82))
            icon.placeholder.isHidden = true
            gridPreviews.setObject(icon, forKey: item.id as NSUUID)
            icon.showSelection(table.selectedRowIndexes.contains(index))
            let url = try? store.resolve(item)
            let access = url.map(DropShelfFileAccess.init)
            defer { withExtendedLifetime(access) {} }
            icon.imageView.image = url.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSImage(systemSymbolName: item.kind == .link ? "link" : "doc.text", accessibilityDescription: nil)
            icon.selected = { [weak self] event in
                guard let self, let index = self.rows.firstIndex(where: { $0.id == item.id }) else { return }
                self.table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: event.modifierFlags.contains(.command))
            }
            icon.doubleClicked = { [weak self] in self?.openFileItem(item.id) }
            icon.itemContextMenu = { [weak self] in
                guard let self, let index = self.rows.firstIndex(where: { $0.id == item.id }) else { return nil }
                return self.fileContextMenu(forRow: index)
            }
            icon.operations = { [weak self] in self?.controller?.copyByDefault == true ? .copy : [.copy, .move] }
            icon.begin = { [weak self, weak icon] event in
                guard let self, let icon else { return [] }
                do {
                    let point = icon.convert(event.locationInWindow, from: nil)
                    let selected = self.selectedItems
                    let items = try selected.map { value -> NSDraggingItem in
                        let drag = NSDraggingItem(pasteboardWriter: try self.writer(value))
                        drag.setDraggingFrame(NSRect(x: point.x - 35, y: point.y - 30, width: 70, height: 60), contents: icon.imageView.image)
                        return drag
                    }
                    self.isDraggingItems = !items.isEmpty
                    if !items.isEmpty { self.dropOverlay.isHidden = true }
                    return items
                } catch { self.message(error.localizedDescription, failed: true); return [] }
            }
            icon.ended = { [weak self] in self?.finishDrag($0) }
            icon.shortcut = { [weak self] in self?.key($0) ?? false }
            var detail = ""
            if let url {
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentTypeKey, .contentModificationDateKey])
                detail = values?.isDirectory == true ? "文件夹" : values?.fileSize.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "文件"
                let imageExtension = UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
                if values?.isDirectory != true, item.kind == .image || imageExtension || values?.contentType?.conforms(to: .image) == true {
                    loadGridThumbnail(at: url, metadata: values, into: icon)
                }
            }
            let tile = makeGridTile(visual: icon, title: item.title, detail: detail)
            tile.preview = icon
            stack.addArrangedSubview(tile)
        }
        while stack.arrangedSubviews.count < 3 { stack.addArrangedSubview(NSView()) }
        return stack
    }
    private var gridItemCount: Int { rows.isEmpty ? 0 : rows.count + 1 }

    private func makeGridTile(visual: NSView, title: String, detail: String) -> DropShelfTile {
        let label = NSTextField(labelWithString: title)
        label.alignment = .center; label.lineBreakMode = .byTruncatingMiddle
        label.font = .systemFont(ofSize: 12, weight: .medium)
        let subtitle = NSTextField(labelWithString: detail)
        subtitle.alignment = .center; subtitle.font = .systemFont(ofSize: 10); subtitle.textColor = .secondaryLabelColor
        let tile = DropShelfTile(views: [visual, label, subtitle])
        tile.orientation = .vertical; tile.spacing = 3; tile.alignment = .centerX
        tile.setCustomSpacing(0, after: visual)
        NSLayoutConstraint.activate([
            visual.heightAnchor.constraint(equalToConstant: 82),
            label.widthAnchor.constraint(lessThanOrEqualToConstant: 115)
        ])
        return tile
    }

    private func gridFinderTile() -> NSView {
        let title = "在 Finder 中显示"
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "arrowshape.turn.up.right.circle", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 42, weight: .regular))
        icon.imageScaling = .scaleNone
        icon.contentTintColor = .secondaryLabelColor
        let tile = makeGridTile(visual: icon, title: title, detail: " ")
        let button = NSButton(title: "", target: self, action: #selector(revealInFinder))
        button.isBordered = false
        button.setAccessibilityLabel(title)
        tile.addSubview(button)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: tile.leadingAnchor),
            button.trailingAnchor.constraint(equalTo: tile.trailingAnchor),
            button.topAnchor.constraint(equalTo: tile.topAnchor),
            button.bottomAnchor.constraint(equalTo: tile.bottomAnchor)
        ])
        return tile
    }

    private func loadGridThumbnail(at url: URL, metadata: URLResourceValues?, into preview: DropShelfPreview) {
        let maximumPixels = Int(110 * max(1, backingScaleFactor))
        let modified = metadata?.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0
        let size = metadata?.fileSize ?? -1
        let key = "\(url.absoluteString)|\(modified)|\(size)|\(maximumPixels)" as NSString
        if let cached = Self.gridThumbnails.object(forKey: key) {
            preview.imageView.image = cached
            return
        }
        // A recycled table view must not cancel an otherwise useful decode.
        let access = DropShelfFileAccess(url)
        Self.gridThumbnailQueue.addOperation { [weak preview, access] in
            defer { withExtendedLifetime(access) {} }
            let options = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumPixels
            ] as CFDictionary
            let direct = CGImageSourceCreateWithURL(access.url as CFURL, nil).flatMap {
                CGImageSourceCreateThumbnailAtIndex($0, 0, options)
            }
            var decoded = direct
            if decoded == nil, (0...32 * 1024 * 1024).contains(size),
               let bytes = try? Data(contentsOf: access.url, options: .mappedIfSafe),
               let source = CGImageSourceCreateWithData(bytes as CFData, nil) {
                decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options)
            }
            if let decoded {
                DispatchQueue.main.async { [weak preview] in
                    let image = NSImage(cgImage: decoded, size: .zero)
                    Self.gridThumbnails.setObject(image, forKey: key, cost: decoded.bytesPerRow * decoded.height)
                    preview?.imageView.image = image
                }
                return
            }
            // Quick Look can handle image encodings and provider URLs that ImageIO cannot open.
            let scale = CGFloat(maximumPixels) / 110
            let request = QLThumbnailGenerator.Request(fileAt: access.url, size: CGSize(width: 110, height: 110), scale: scale, representationTypes: .thumbnail)
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak preview, access] representation, _ in
                _ = access
                guard let representation else { return }
                DispatchQueue.main.async { [weak preview] in
                    let image = representation.nsImage
                    Self.gridThumbnails.setObject(image, forKey: key, cost: representation.cgImage.bytesPerRow * representation.cgImage.height)
                    preview?.imageView.image = image
                }
            }
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        for (index, item) in rows.enumerated() {
            gridPreviews.object(forKey: item.id as NSUUID)?.showSelection(table.selectedRowIndexes.contains(index))
        }
    }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        guard tableView === gridTable else { return true }
        // Grid rows contain three independent tiles; never keep a second row selection.
        table.deselectAll(nil)
        return false
    }
    private var contentTitle: String {
        let folders = !rows.isEmpty && rows.allSatisfy { item in
            guard let url = try? store.resolve(item) else { return false }
            return (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
        if folders { return "\(rows.count) 个文件夹" }
        let documents = !rows.isEmpty && rows.allSatisfy { item in
            if item.kind == .text { return true }
            guard item.kind == .file, let type = UTType(filenameExtension: (item.title as NSString).pathExtension) else { return false }
            return type.conforms(to: .text) || type.conforms(to: .pdf)
        }
        return "\(rows.count) " + (documents ? "个文档" : "项")
    }
    @objc private func disclosureAction() { if expanded { showShelfOptions() } else { toggleDetails() } }
    @objc private func changeViewMode(_ sender: NSButton) {
        gridMode = sender === gridButton
        updateViewControlSelection()
        let content = gridMode ? gridTable : table
        content.frame.size.width = contentScroll.contentSize.width
        contentScroll.documentView = content
        content.sizeLastColumnToFit()
        refresh()
        makeFirstResponder(content)
    }
    @objc private func showSortMenu() {
        let menu = NSMenu()
        for (index, title) in ["原始顺序", "名称", "内容类型"].enumerated() {
            let item = NSMenuItem(title: title, action: #selector(changeSort(_:)), keyEquivalent: "")
            item.target = self; item.tag = index; item.state = index == sortMode ? .on : .off; menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: sortControl)
    }
    @objc private func changeSort(_ sender: NSMenuItem) { sortMode = sender.tag; refresh() }
    private func showShelfOptions() {
        let menu = NSMenu()
        let entries: [(String, Selector)] = [
            (store.shelf(shelfID)?.pinned == true ? "取消保留历史记录" : "保留在历史记录", #selector(pinFromMenu)),
            ("重命名暂存架…", #selector(renameFromMenu)), ("复制内容", #selector(copyContents)),
            ("粘贴内容", #selector(pasteContents)), ("在 Finder 中显示", #selector(revealInFinder)),
            ("清空暂存架", #selector(clearContents)),
            ("取消加载", #selector(cancelImports)), ("关闭暂存架", #selector(closeFromMenu))
        ]
        for (title, selector) in entries { let item = NSMenuItem(title: title, action: selector, keyEquivalent: ""); item.target = self; menu.addItem(item) }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: disclosure)
    }
    @objc private func pinFromMenu() {
        do { try store.pin(shelfID, value: store.shelf(shelfID)?.pinned != true); refresh() } catch { message(error.localizedDescription, failed: true) }
    }
    @objc private func closeFromMenu() { dismissAnimated() }
    @objc private func renameFromMenu() {
        let alert = NSAlert(); alert.messageText = "重命名暂存架"; alert.addButton(withTitle: "保存"); alert.addButton(withTitle: "取消")
        let field = NSTextField(string: store.shelf(shelfID)?.title ?? "暂存架"); field.frame.size = NSSize(width: 240, height: 24); alert.accessoryView = field
        alert.beginSheetModal(for: self) { [weak self] result in
            guard result == .alertFirstButtonReturn, !field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let self else { return }
            do { try self.store.rename(self.shelfID, title: field.stringValue); self.refresh() } catch { self.message(error.localizedDescription, failed: true) }
        }
    }
    private func fileContextMenu(at point: NSPoint) -> NSMenu? {
        let target = dropOverlay.primaryMouseTarget(at: point)
        if let preview = target as? DropShelfPreview { return preview.itemContextMenu?() }
        guard target === table else { return nil }
        let index = table.row(at: table.convert(point, from: nil))
        guard rows.indices.contains(index) else { return nil }
        return fileContextMenu(forRow: index)
    }

    private func fileContextMenu(forRow index: Int) -> NSMenu {
        if !table.selectedRowIndexes.contains(index) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        return fileContextMenu(for: rows[index], fileSelection: selectedItems)
    }

    private func fileContextMenu(for item: DropShelfStore.Item, fileSelection: [DropShelfStore.Item]? = nil) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
            entry.target = self
            entry.representedObject = item.id
            menu.addItem(entry)
        }
        let selection = fileSelection ?? [item]
        if item.kind == .file || item.asset != nil {
            add("打开", #selector(openContextItem(_:)))
            addFileUtilityActions(to: menu, items: selection)
            add("快速查看", #selector(previewContextItem(_:)))
            add("在 Finder 中显示", #selector(revealContextItem(_:)))
            add("显示信息", #selector(showContextFileInfo(_:)))
            menu.addItem(.separator())
        }
        add("复制", #selector(copyContextItem(_:)))
        if allFileBacked(selection) { addFileShareAction(to: menu, items: selection) }
        addFileTransferActions(to: menu, items: selection)
        menu.addItem(.separator())
        add("从暂存架移除", #selector(removeContextItem(_:)))
        return menu
    }

    private func allFileBacked(_ items: [DropShelfStore.Item]) -> Bool {
        !items.isEmpty && items.allSatisfy { $0.kind == .file || $0.asset != nil }
    }

    private func addFileSelectionAction(_ title: String, _ action: Selector, items: [DropShelfStore.Item], to menu: NSMenu) {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
        entry.target = self
        entry.representedObject = items.map(\.id)
        menu.addItem(entry)
    }

    private func addFileUtilityActions(to menu: NSMenu, items: [DropShelfStore.Item]) {
        guard allFileBacked(items) else { return }
        addFileSelectionAction("打开方式…", #selector(openContextFilesWith(_:)), items: items, to: menu)
    }

    private func showSystemFileActions(_ sender: NSMenuItem, page: String) {
        guard let ids = sender.representedObject as? [UUID] else { return }
        do {
            let urls = try resolveSelection(ids).map { item -> URL in
                guard let url = try store.resolve(item), url.isFileURL else { throw DropShelfStore.Failure.unavailable }
                return url
            }
            let access = DropShelfPreviewAccess(urls)
            guard urls.allSatisfy({ FileManager.default.isReadableFile(atPath: $0.path) }) else {
                throw DropShelfStore.Failure.unavailable
            }
            presentFileActions(urls, page, access, .dropShelf(shelfID))
        } catch { message(error.localizedDescription, failed: true) }
    }

    @objc private func openContextFilesWith(_ sender: NSMenuItem) {
        showSystemFileActions(sender, page: "open")
    }

    private func addFileShareAction(to menu: NSMenu, items: [DropShelfStore.Item]) {
        addFileSelectionAction("分享…", #selector(shareContextFiles(_:)), items: items, to: menu)
    }

    @objc private func shareContextFiles(_ sender: NSMenuItem) {
        showSystemFileActions(sender, page: "share")
    }

    private func addFileTransferActions(to menu: NSMenu, items: [DropShelfStore.Item]) {
        guard allFileBacked(items) else { return }
        addFileSelectionAction("复制到…", #selector(copyContextFilesToFolder(_:)), items: items, to: menu)
        if items.allSatisfy({ $0.kind == .file && $0.asset == nil }) {
            addFileSelectionAction("移动到…", #selector(moveContextFilesToFolder(_:)), items: items, to: menu)
        }
    }

    private func resolveSelection(_ ids: [UUID]) throws -> [DropShelfStore.Item] {
        guard let shelf = store.shelf(shelfID), !ids.isEmpty else { throw DropShelfStore.Failure.unavailable }
        let byID = Dictionary(uniqueKeysWithValues: shelf.items.map { ($0.id, $0) })
        let items = ids.compactMap { byID[$0] }
        guard items.count == ids.count, allFileBacked(items) else { throw DropShelfStore.Failure.unavailable }
        return items
    }

    private func chooseTransferFolder(for ids: [UUID], operation: DropShelfFileTransfer.Operation) {
        guard attachedSheet == nil, fileTransferInProgress == nil else { return }
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.canCreateDirectories = true
        picker.allowsMultipleSelection = false
        let moving = operation == .move
        picker.prompt = moving ? "移动到这里" : "复制到这里"
        picker.message = moving ? "原文件将移到所选文件夹。仅支持同一磁盘卷；同名文件不会覆盖。"
                                 : "选取目标文件夹；同名文件不会覆盖。"
        picker.beginSheetModal(for: self) { [weak self] response in
            guard response == .OK, let folder = picker.url else { return }
            self?.runTransfer(ids, to: folder, operation: operation)
        }
    }

    func runTransfer(_ ids: [UUID], to folder: URL, operation: DropShelfFileTransfer.Operation) {
        guard fileTransferInProgress == nil else { return }
        do {
            let items = try resolveSelection(ids)
            let destination = DropShelfFileAccess(folder)
            let storage = store.directory.resolvingSymlinksInPath().standardizedFileURL.path
            let target = folder.resolvingSymlinksInPath().standardizedFileURL.path
            guard target != storage, !target.hasPrefix(storage + "/") else { throw DropShelfStore.Failure.invalidAsset }
            var prepared: [(DropShelfFileTransfer.Item, DropShelfFileAccess)] = []
            var preparationFailures: [String] = []
            for item in items {
                do {
                    guard let source = try store.resolve(item), source.isFileURL else { throw DropShelfStore.Failure.unavailable }
                    let access = DropShelfFileAccess(source)
                    if operation == .move {
                        let path = source.resolvingSymlinksInPath().standardizedFileURL.path
                        guard item.kind == .file, item.asset == nil, path != storage,
                              !path.hasPrefix(storage + "/"), !storage.hasPrefix(path == "/" ? "/" : path + "/") else {
                            throw DropShelfStore.Failure.invalidAsset
                        }
                    }
                    prepared.append((.init(id: item.id, source: source, name: item.asset == nil ? source.lastPathComponent : item.title), access))
                } catch { preparationFailures.append(item.title + "：" + error.localizedDescription) }
            }
            let sources = prepared
            let priorFailures = preparationFailures
            fileTransferInProgress = operation
            DispatchQueue.global(qos: .userInitiated).async {
                let input = sources.map(\.0)
                let results = operation == .move ? DropShelfFileTransfer.move(input, to: folder)
                                                 : DropShelfFileTransfer.copy(input, to: folder)
                DispatchQueue.main.async {
                    withExtendedLifetime((sources, destination)) {
                        self.finishTransfer(results, priorFailures: priorFailures, operation: operation)
                    }
                }
            }
        } catch { message(error.localizedDescription, failed: true) }
    }

    private func finishTransfer(_ results: [DropShelfFileTransfer.Outcome], priorFailures: [String],
                                operation: DropShelfFileTransfer.Operation) {
        defer { fileTransferInProgress = nil }
        var failures = priorFailures
        var trackingFailures: [String] = []
        var completed = 0
        for outcome in results {
            switch outcome.result {
            case .failure(let error):
                failures.append(outcome.item.name + "：" + error.localizedDescription)
            case .success(let url):
                completed += 1
                if operation == .move, controller?.store === store,
                   let item = store.shelf(shelfID)?.items.first(where: { $0.id == outcome.item.id }) {
                    do { try store.refreshReference(item, in: shelfID, resolved: url) }
                    catch { trackingFailures.append(outcome.item.name + "：文件已移动，但暂存架未能更新引用。" + error.localizedDescription) }
                }
            }
        }
        guard isVisible else { return }
        if operation == .move { refresh() }
        var summary = (operation == .move ? "已移动 " : "已复制 ") + "\(completed) 项"
        if !failures.isEmpty { summary += "，\(failures.count) 项未完成" }
        if !trackingFailures.isEmpty { summary += "，\(trackingFailures.count) 项引用未更新" }
        let issues = failures + trackingFailures
        message(summary, failed: !issues.isEmpty)
        guard !issues.isEmpty, attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = summary
        alert.informativeText = (Array(issues.prefix(10)) + (issues.count > 10 ? ["另有 \(issues.count - 10) 项。"] : [])).joined(separator: "\n")
        alert.addButton(withTitle: "好")
        alert.beginSheetModal(for: self)
    }

    @objc private func copyContextFilesToFolder(_ sender: NSMenuItem) {
        if let ids = sender.representedObject as? [UUID] { chooseTransferFolder(for: ids, operation: .copy) }
    }
    @objc private func moveContextFilesToFolder(_ sender: NSMenuItem) {
        if let ids = sender.representedObject as? [UUID] { chooseTransferFolder(for: ids, operation: .move) }
    }

    @objc private func showContextFileInfo(_ sender: NSMenuItem) {
        guard attachedSheet == nil, let item = contextItem(sender) else { return }
        do {
            guard let url = try store.resolve(item), url.isFileURL else { throw DropShelfStore.Failure.unavailable }
            let access = DropShelfFileAccess(url)
            guard FileManager.default.isReadableFile(atPath: url.path) else { throw DropShelfStore.Failure.unavailable }
            let values = try url.resourceValues(forKeys: [.localizedNameKey, .contentTypeKey, .isDirectoryKey,
                                                        .fileSizeKey, .contentModificationDateKey])
            let folder = values.isDirectory == true
            let type = values.contentType?.localizedDescription ?? (folder ? "文件夹" : "文件")
            let size = folder ? nil : values.fileSize.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
            let location = item.asset == nil ? url.deletingLastPathComponent().path : "暂存架内部存储"
            let details: [(String, String?)] = [
                ("种类", type), ("大小", size), ("位置", location),
                ("修改时间", values.contentModificationDate?.formatted(date: .abbreviated, time: .shortened))
            ]
            let alert = NSAlert()
            alert.messageText = item.asset == nil ? values.localizedName ?? item.title : item.title
            alert.informativeText = details.compactMap { label, value in value.map { label + "：" + $0 } }.joined(separator: "\n")
            alert.icon = NSWorkspace.shared.icon(forFile: url.path)
            alert.addButton(withTitle: "好")
            if item.asset == nil { alert.addButton(withTitle: "在 Finder 中显示") }
            alert.beginSheetModal(for: self) { response in
                withExtendedLifetime(access) {
                    if response == .alertSecondButtonReturn { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
            }
        } catch { message("无法读取文件信息：" + error.localizedDescription, failed: true) }
    }

    private func contextItem(_ sender: NSMenuItem) -> DropShelfStore.Item? {
        guard let id = sender.representedObject as? UUID else { return nil }
        return store.shelf(shelfID)?.items.first { $0.id == id }
    }
    @objc private func openContextItem(_ sender: NSMenuItem) {
        if let item = contextItem(sender) { openFileItem(item.id) }
    }
    @objc private func previewContextItem(_ sender: NSMenuItem) {
        if let item = contextItem(sender) { previewItems([item]) }
    }
    @objc private func revealContextItem(_ sender: NSMenuItem) {
        if let item = contextItem(sender) { revealItemsInFinder([item]) }
    }
    @objc private func copyContextItem(_ sender: NSMenuItem) {
        if let item = contextItem(sender) { copyItems([item]) }
    }
    @objc private func removeContextItem(_ sender: NSMenuItem) {
        if let item = contextItem(sender) { removeItems([item]) }
    }

    @objc private func openClickedListItem(_ sender: NSTableView) {
        guard sender === table, rows.indices.contains(sender.clickedRow) else { return }
        openFileItem(rows[sender.clickedRow].id)
    }

    private func openFileItem(_ id: UUID) {
        guard let item = store.shelf(shelfID)?.items.first(where: { $0.id == id }),
              item.kind == .file || item.asset != nil else { return }
        do {
            guard let url = try store.resolve(item), url.isFileURL else { throw DropShelfStore.Failure.unavailable }
            let access = DropShelfFileAccess(url)
            guard FileManager.default.isReadableFile(atPath: url.path) else { throw DropShelfStore.Failure.unavailable }
            openFileURL(url) { [weak self, access] error in
                withExtendedLifetime(access) {
                    guard let error else { return }
                    DispatchQueue.main.async { [weak self] in
                        self?.message("无法打开：\(error.localizedDescription)", failed: true)
                    }
                }
            }
        } catch { message("无法打开：\(error.localizedDescription)", failed: true) }
    }

    @objc private func revealInFinder() { revealItemsInFinder(selectedItems) }

    @objc private func revealListItem(_ sender: NSButton) {
        let row = table.row(for: sender)
        guard rows.indices.contains(row) else { return }
        revealItemsInFinder([rows[row]])
    }

    private func revealItemsInFinder(_ items: [DropShelfStore.Item]) {
        do {
            let urls = try items.compactMap { try store.resolve($0) }
            for url in urls where url.startAccessingSecurityScopedResource() { heldAccess.append(url) }
            guard !urls.isEmpty else { message("文字和链接可从复制菜单获取"); return }
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        } catch { message(error.localizedDescription, failed: true) }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { tableView === gridTable ? (gridItemCount + 2) / 3 : rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === gridTable { return gridRow(row) }
        let item = rows[row]
        let symbol = item.kind == .image ? "photo" : item.kind == .link ? "link" : item.kind == .text ? "text.alignleft" : "doc"
        let url = try? store.resolve(item)
        let access = url.map(DropShelfFileAccess.init)
        defer { withExtendedLifetime(access) {} }
        let values = try? url?.resourceValues(forKeys: [.localizedNameKey, .isDirectoryKey, .fileSizeKey])
        let icon = NSImageView(image: url.map { NSWorkspace.shared.icon(forFile: $0.path) }
            ?? NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.imageScaling = .scaleProportionallyDown
        let label = NSTextField(labelWithString: values?.localizedName ?? item.title)
        label.lineBreakMode = .byTruncatingMiddle
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let view = DropShelfListItemView(views: [icon, label, spacer])
        view.alignment = .centerY; view.spacing = 8
        view.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 20).isActive = true
        if let url, url.isFileURL {
            if let values {
                let text = values.isDirectory == true ? "文件夹" : values.fileSize.map {
                    ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)
                }
                if let text {
                    let detail = NSTextField(labelWithString: text)
                    detail.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
                    detail.textColor = .secondaryLabelColor
                    detail.setContentCompressionResistancePriority(.required, for: .horizontal)
                    view.addArrangedSubview(detail)
                }
            }
            let reveal = NSButton(title: "", target: self, action: #selector(revealListItem(_:)))
            reveal.image = NSImage(systemSymbolName: "chevron.right.circle.fill", accessibilityDescription: nil)
            reveal.imagePosition = .imageOnly; reveal.isBordered = false; reveal.contentTintColor = .secondaryLabelColor
            reveal.toolTip = "在 Finder 中显示"; reveal.setAccessibilityLabel("在 Finder 中显示：\(label.stringValue)")
            view.addArrangedSubview(reveal)
        }
        return view
    }
    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        tableView.setDropRow(row, dropOperation: .above)
        return info.draggingSource as? NSTableView === table ? (sortMode == 0 ? .move : []) : .copy
    }
    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        if info.draggingSource as? NSTableView === table {
            guard let text = info.draggingPasteboard.string(forType: DropShelfController.marker), let id = UUID(uuidString: text) else { return false }
            do {
                try store.reorder(shelfID, item: id, before: rows.indices.contains(row) ? rows[row].id : nil)
                reorderResult = .saved
                refresh()
                return true
            } catch {
                reorderResult = .failed
                message(error.localizedDescription, failed: true)
                return false
            }
        }
        guard receivedSequence != info.draggingSequenceNumber else { return true }
        receivedSequence = info.draggingSequenceNumber
        return receive(info.draggingPasteboard, isDrag: true)
    }
    @discardableResult func receive(_ board: NSPasteboard, isDrag: Bool = false) -> Bool {
        guard isVisible, let items = board.pasteboardItems, !items.isEmpty else { return false }
        let promises: [DropShelfReceiving] = isDrag ? (board.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver] ?? []).map(DropShelfNativePromise.init) : []
        let promiseAccepted = !promises.isEmpty && receivePromises(promises)
        var accepted = 0; var duplicates = 0; var failures: [String] = []
        for item in items {
            // A promised item may also advertise a URL or thumbnail; prefer its promise once.
            if !promises.isEmpty && item.types.contains(where: { NSFilePromiseReceiver.readableDraggedTypes.contains($0.rawValue) }) { continue }
            do {
                let added: Bool
                let internalTransfer = item.string(forType: DropShelfController.marker).flatMap(UUID.init(uuidString:)) != nil
                if internalTransfer, let text = item.string(forType: .URL) { added = try store.addText(text, link: true, to: shelfID) }
                else if internalTransfer, let text = item.string(forType: .string) { added = try store.addText(text, to: shelfID) }
                else if let text = item.string(forType: .fileURL), let url = URL(string: text), url.isFileURL { added = try store.addFile(url, to: shelfID) }
                else if let image = DropShelfController.imageTypes.first(where: { item.types.contains($0.0) }), let data = item.data(forType: image.0) {
                    added = try store.addAsset(data, name: "图片." + image.1, kind: .image, to: shelfID)
                }
                else if let text = item.string(forType: .URL) { added = try store.addText(text, link: true, to: shelfID) }
                else if let text = item.string(forType: .string) { added = try store.addText(text, to: shelfID) }
                else { failures.append("不支持的拖入类型"); continue }
                if added { accepted += 1 } else { duplicates += 1 }
            } catch { failures.append(error.localizedDescription) }
        }
        refresh()
        if !promiseAccepted || accepted + duplicates > 0 || !failures.isEmpty {
            message("已加入 \(accepted) 项" + (duplicates > 0 ? "，\(duplicates) 项已存在" : "") + (failures.isEmpty ? "" : "；" + failures.joined(separator: "；")), failed: !failures.isEmpty)
        }
        let received = accepted + duplicates > 0 || promiseAccepted
        if isDrag && received { receivedDrop = true }
        return received
    }
    func receivePromises(_ promises: [DropShelfReceiving]) -> Bool {
        guard !promises.isEmpty else { return false }
        do {
            let estimates = promises.map { max(1, $0.expectedCount) }
            let count = estimates.reduce(0, +)
            guard count + rows.count <= 1000 else { throw DropShelfStore.Failure.limit }
            let batch = try DropShelfImport(root: store.directory, count: count)
            batches[batch.id] = batch; refresh()
            // Register every request before the native accepting callback returns, always
            // using one destination. Freeze each result inside its coordinated reader,
            // before returning control to another writer of the same pathname.
            for (position, receiver) in promises.enumerated() {
                receiver.receive(at: batch.directory, queue: batch.queue) { [weak self, batch, receiver] url, error in
                    let result: (URL, Error?)
                    do {
                        if let error { throw error }
                        result = (try batch.capture(url), nil)
                    } catch {
                        // An error URL may point to nothing, partial data, or an unrelated
                        // result. Never inspect/delete it; discard the private batch at end.
                        result = (batch.directory, error)
                    }
                    DispatchQueue.main.async {
                        batch.results[position, default: []].append(result)
                        batch.remaining -= 1
                        guard batch.remaining == 0 else { return }
                        defer {
                            batch.finished()
                            self?.batches.removeValue(forKey: batch.id)
                            self?.refresh()
                        }
                        guard let self, batch.valid else { return }
                        var accepted = 0
                        var failures: [String] = []
                        for index in promises.indices {
                            let names = promises[index].names
                            let results = (batch.results[index] ?? []).sorted {
                                (names.firstIndex(of: $0.0.lastPathComponent) ?? 0) < (names.firstIndex(of: $1.0.lastPathComponent) ?? 0)
                            }
                            for (file, error) in results {
                                do {
                                    if let error { throw error }
                                    if try self.store.adoptPromise(file, from: batch.stagingDirectory, to: self.shelfID) { accepted += 1 }
                                } catch { failures.append(error.localizedDescription) }
                            }
                        }
                        _ = receiver
                        self.pendingImportFailures.append(contentsOf: failures)
                        // The current batch is still registered until the defer runs.
                        // Save errors until the loading badge can give way to feedback.
                        if self.batches.count == 1 {
                            self.showImportResult("已接收 \(accepted) 项")
                        }
                    }
                }
                // Legacy sources may advertise one file type but several names. AppKit
                // only makes fileNames available after the request has been registered.
                batch.remaining += max(estimates[position], receiver.names.count) - estimates[position]
            }
            return true
        } catch { message(error.localizedDescription, failed: true); return false }
    }
    @objc func cancelImports() {
        for batch in batches.values { batch.valid = false }
        batches.removeAll(); showImportResult("已取消加载；源文件保持原样"); refresh()
    }
    private func showImportResult(_ summary: String) {
        let failures = pendingImportFailures
        pendingImportFailures.removeAll()
        message(summary + (failures.isEmpty ? "" : "；" + failures.joined(separator: "；")), failed: !failures.isEmpty)
    }
    @objc private func clearContents() {
        cancelImports()
        do { try store.remove(shelfID); refresh(); message("已清空暂存内容，未删除源文件") }
        catch { message(error.localizedDescription, failed: true) }
    }
    private var selectedItems: [DropShelfStore.Item] {
        let indexes = table.selectedRowIndexes
        return indexes.isEmpty ? rows : indexes.compactMap { rows.indices.contains($0) ? rows[$0] : nil }
    }
    private func writer(_ item: DropShelfStore.Item) throws -> NSPasteboardItem {
        let output = NSPasteboardItem()
        output.setString(item.id.uuidString, forType: DropShelfController.marker)
        if let url = try store.resolve(item) {
            let scoped = url.startAccessingSecurityScopedResource()
            if scoped { heldAccess.append(url) }
            guard FileManager.default.isReadableFile(atPath: url.path) else { throw DropShelfStore.Failure.unavailable }
            output.setString(url.absoluteString, forType: .fileURL)
            if item.kind == .image {
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image), !type.isDynamic {
                    output.setData(data, forType: .init(type.identifier))
                }
            }
        } else if let value = item.value {
            output.setString(value, forType: .string)
            if item.kind == .link { output.setString(value, forType: .URL) }
            // Finder receives a real generated file; editors retain the original string/URL representation.
            let ext = item.kind == .link ? "webloc" : "txt"
            let url = store.assetsDirectory.appendingPathComponent(item.id.uuidString + "." + ext)
            if item.kind == .link { try PropertyListSerialization.data(fromPropertyList: ["URL": value], format: .xml, options: 0).write(to: url, options: .atomic) }
            else { try Data(value.utf8).write(to: url, options: .atomic) }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            output.setString(url.absoluteString, forType: .fileURL)
        }
        return output
    }
    private func releaseAccess() { heldAccess.forEach { $0.stopAccessingSecurityScopedResource() }; heldAccess.removeAll() }
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        do { return try writer(rows[row]) } catch { message(error.localizedDescription, failed: true); return nil }
    }
    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        dropOverlay.isHidden = true
        isDraggingItems = !rowIndexes.isEmpty
    }
    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        finishDrag(operation)
    }
    private func finishDrag(_ operation: NSDragOperation) {
        dropOverlay.isHidden = false
        releaseAccess(); isDraggingItems = false
        if let result = reorderResult {
            reorderResult = nil
            if result == .saved { message("已调整暂存顺序") }
            return
        }
        if !operation.isEmpty {
            refreshFiles()
            message(operation.contains(.move) ? "已由目标接收（移动）" : "已由目标接收（复制）")
            controller?.recordUse(shelfID)
            if !keepVisibleAfterDrop, controller?.keepOpen != true, store.shelf(shelfID)?.pinned != true { dismissAnimated() }
        } else { message("拖动已取消或目标未接收，暂存内容已保留") }
    }
    @objc private func copyContents() { copyItems(selectedItems) }
    private func copyItems(_ items: [DropShelfStore.Item]) {
        do {
            let objects = try items.map(writer)
            guard !objects.isEmpty else { return }
            NSPasteboard.general.clearContents()
            guard NSPasteboard.general.writeObjects(objects) else { throw DropShelfStore.Failure.unavailable }
            controller?.recordUse(shelfID)
            message("已复制 \(objects.count) 项")
        } catch { message(error.localizedDescription, failed: true) }
        // Scope grants are held until the shelf closes; pasteboard consumers can read asynchronously.
    }
    private func removeItems(_ items: [DropShelfStore.Item]) {
        do { try store.remove(shelfID, items: Set(items.map(\.id))); refresh(); message("已从暂存架移除，未删除源文件") }
        catch { message(error.localizedDescription, failed: true) }
    }
    private func previewItems(_ items: [DropShelfStore.Item]) {
        do {
            let urls = try items.compactMap { try store.resolve($0) }
            let access = DropShelfPreviewAccess(urls)
            if !urls.isEmpty { FilePreview.shared.show(urls, retaining: access, owner: .dropShelf(shelfID)) }
        } catch { message(error.localizedDescription, failed: true) }
    }
    @objc private func pasteContents() { _ = receive(.general) }
    private func key(_ event: NSEvent) -> Bool {
        let command = event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command)
        if command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "w": dismissAnimated(); return true
            case "c": copyContents(); return true
            case "v": pasteContents(); return true
            default: break
            }
        }
        if event.keyCode == 51 || event.keyCode == 117 {
            if expanded && gridMode && table.selectedRowIndexes.isEmpty {
                message("请先选择要移除的内容"); return true
            }
            cancelImports()
            removeItems(selectedItems)
            return true
        }
        if event.keyCode == 49 {
            previewItems(selectedItems)
            return true
        }
        return false
    }
    func refreshFiles() {
        guard !refreshInProgress, !isDraggingItems, fileTransferInProgress != .move else { return }
        refreshInProgress = true; defer { refreshInProgress = false }
        // Resolve bookmarks again rather than retaining a stale path after a Finder move/rename.
        var missing = Set<UUID>()
        var changedFiles = Set<UUID>()
        for item in rows where item.kind == .file || item.asset != nil {
            do {
                let resolved: URL?
                do { resolved = try store.resolve(item) }
                catch {
                    // Bookmark resolution can report "not found" when traversal is denied.
                    // Confirm against the saved path instead of deleting on that error alone.
                    let cocoa = error as NSError
                    guard cocoa.domain == NSCocoaErrorDomain,
                          [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(cocoa.code),
                          let saved = item.url else {
                        message(error.localizedDescription, failed: true); continue
                    }
                    resolved = saved
                }
                if let url = resolved {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    // Boolean existence checks also return false for permission/volume errors.
                    // Let the error-aware path below remove only definite missing-file errors.
                    let version = FileVersion(try FileManager.default.attributesOfItem(atPath: url.path))
                    if fileVersions.updateValue(version, forKey: item.id) != version { changedFiles.insert(item.id) }
                    try store.refreshReference(item, in: shelfID, resolved: url)
                }
            } catch {
                let cocoa = error as NSError
                if cocoa.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(cocoa.code) { missing.insert(item.id) }
                else { message(error.localizedDescription, failed: true) }
            }
        }
        if !missing.isEmpty {
            do { try store.remove(shelfID, items: missing); message("\(missing.count) 项文件已消失，已从暂存架移除", failed: true) }
            catch { message(error.localizedDescription, failed: true) }
        }
        if rows.prefix(3).contains(where: { changedFiles.contains($0.id) }) { compactThumbnails.cancel() }
        if !changedFiles.isEmpty || displayRows() != rows { refresh() }
    }
    var feedbackText: String { feedbackLabel.stringValue }
    private func updateReceivingAppearance() {
        let loading = !batches.isEmpty
        loadingView.setLoading(loading && !showsDragEntry)
        preview.placeholder.isHidden = !rows.isEmpty || loading
        let showsFailure = feedbackFailed && !loading && !showsDragEntry
        // Errors use the compact capsule's space rather than changing the window size.
        capsule.isHidden = expanded || showsFailure || (loading && rows.isEmpty)
        feedbackLabel.isHidden = !showsFailure
    }
    private func message(_ text: String, failed: Bool = false) {
        feedbackLabel.stringValue = text
        feedbackLabel.toolTip = failed ? text : nil
        feedbackLabel.setAccessibilityValue(text)
        feedbackFailed = failed
        if showsDragEntry {
            entryPrompt.stringValue = failed ? text : "放置你的内容项"
        } else {
            filename.toolTip = text
        }
        updateReceivingAppearance()
    }
    func windowWillClose(_ notification: Notification) {
        visibility.cancel()
        dropOverlay.cancelDockAnimation()
        resizeTimer?.invalidate(); resizeTimer = nil
        outsideMonitors.forEach(NSEvent.removeMonitor); outsideMonitors.removeAll()
        compactThumbnails.cancel()
        cancelImports(); releaseAccess()
        FilePreview.shared.dismiss(owner: .dropShelf(shelfID))
        FileActionsWindow.shared.dismiss(owner: .dropShelf(shelfID))
        controller?.closed(self)
    }
}

final class DropShelfFileAccess {
    let url: URL
    let scoped: Bool
    init(_ url: URL) { self.url = url; scoped = url.startAccessingSecurityScopedResource() }
    deinit { if scoped { url.stopAccessingSecurityScopedResource() } }
}

private final class DropShelfPreviewAccess {
    let grants: [DropShelfFileAccess]
    init(_ urls: [URL]) { grants = urls.map(DropShelfFileAccess.init) }
}

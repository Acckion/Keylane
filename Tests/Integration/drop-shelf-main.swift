// Isolated executable using production shelf, menu-bar, and file-preview code.
// No Keylane services are started and the user's normal preference domain is never opened.
final class ShelfTestPromise: DropShelfReceiving {
    let name: String
    let fail: Bool
    let delay: TimeInterval
    let contents: String?
    let overwrite: Bool
    private(set) var destination: URL?
    var expectedCount: Int { 1 }
    var names: [String] { [name] }
    init(_ name: String, fail: Bool = false, delay: TimeInterval = 0.1, contents: String? = nil, overwrite: Bool = false) {
        self.name = name; self.fail = fail; self.delay = delay; self.contents = contents; self.overwrite = overwrite
    }
    func receive(at destination: URL, queue: OperationQueue, reader: @escaping (URL, Error?) -> Void) {
        self.destination = destination
        queue.addOperation { [self] in
            Thread.sleep(forTimeInterval: delay)
            let url = destination.appendingPathComponent(name)
            do {
                if fail {
                    try Data("partial".utf8).write(to: url)
                    throw NSError(domain: "KeylaneSyntheticPromise", code: 1, userInfo: [NSLocalizedDescriptionKey: "synthetic promise failure"])
                }
                try Data((contents ?? "Synthetic " + name).utf8).write(to: url, options: overwrite ? .atomic : .withoutOverwriting)
                reader(url, nil)
            } catch { reader(url, error) }
        }
    }
}
private final class ShelfTestHeldPromise: DropShelfReceiving {
    let names = ["offscreen-success.txt"]
    let expectedCount = 1
    private var deliver: (() throws -> Void)?
    func receive(at destination: URL, queue: OperationQueue, reader: @escaping (URL, Error?) -> Void) {
        deliver = { [name = names[0]] in
            let url = destination.appendingPathComponent(name)
            try Data("synthetic success".utf8).write(to: url, options: .withoutOverwriting)
            reader(url, nil)
        }
    }
    func complete() throws {
        let callback = deliver!
        deliver = nil
        try callback()
    }
}
final class ShelfTestMultiPromise: DropShelfReceiving {
    let producerQueue = OperationQueue()
    private var registered = false
    var expectedCount: Int { 1 } // Legacy source: one advertised type, two delivered files.
    var names: [String] { registered ? ["ordered-one.txt", "ordered-two.txt"] : [] }
    func receive(at destination: URL, queue: OperationQueue, reader: @escaping (URL, Error?) -> Void) {
        registered = true
        for (index, name) in names.enumerated() {
            producerQueue.addOperation {
                Thread.sleep(forTimeInterval: index == 0 ? 0.3 : 0.05)
                let file = destination.appendingPathComponent(name)
                do {
                    try Data(name.utf8).write(to: file, options: .withoutOverwriting)
                    queue.addOperation { reader(file, nil) }
                } catch { queue.addOperation { reader(file, error) } }
            }
        }
    }
}
// Protocol double for destination callback ordering; not a physical drag session.
final class ShelfTestDragInfo: NSObject, NSDraggingInfo {
    var draggingDestinationWindow: NSWindow?
    let draggingPasteboard: NSPasteboard
    var draggingSource: Any?
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint = .zero
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSequenceNumber = 4321
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var testDraggingItems: [NSDraggingItem] = []
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    init(window: NSWindow, board: NSPasteboard) { draggingDestinationWindow = window; draggingPasteboard = board }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {
        var stop = ObjCBool(false)
        for (index, item) in testDraggingItems.enumerated() {
            block(item, index, &stop)
            if stop.boolValue { break }
        }
    }
}
private func allFixtureViews(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap(allFixtureViews)
}
private func verifyReorderFeedback(on reorderShelf: DropShelfWindow, store: DropShelfStore) throws {
    try store.addText("first", to: reorderShelf.shelfID)
    try store.addText("second", to: reorderShelf.shelfID)
    reorderShelf.refresh()
    let originalIDs = store.shelf(reorderShelf.shelfID)!.items.map(\.id)
    let reorderBoard = NSPasteboard(name: .init("org.keylane.test.shelf-reorder." + UUID().uuidString))
    let reorderItem = NSPasteboardItem()
    reorderItem.setString(originalIDs[0].uuidString, forType: DropShelfController.marker)
    reorderBoard.writeObjects([reorderItem])
    let info = ShelfTestDragInfo(window: reorderShelf, board: reorderBoard)
    info.draggingSource = reorderShelf.table
    let dragPreview = allFixtureViews(reorderShelf.contentView!).compactMap { $0 as? DropShelfPreview }.first!
    let archive = store.directory.appendingPathComponent("shelves.json")
    let backup = store.directory.appendingPathComponent("shelves-before-reorder-test.json")
    try FileManager.default.moveItem(at: archive, to: backup)
    let rejected: Bool
    let feedbackBeforeFinishing: String
    let feedbackAfterFinishing: String
    do {
        defer {
            try! FileManager.default.removeItem(at: archive)
            try! FileManager.default.moveItem(at: backup, to: archive)
        }
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: false)
        rejected = !reorderShelf.tableView(reorderShelf.table, acceptDrop: info, row: originalIDs.count, dropOperation: .above)
        feedbackBeforeFinishing = reorderShelf.feedbackText
        dragPreview.ended?([])
        feedbackAfterFinishing = reorderShelf.feedbackText
    }
    precondition(rejected && store.shelf(reorderShelf.shelfID)!.items.map(\.id) == originalIDs,
           "a failed internal reorder is rejected and rolls back its provisional order")
    precondition(!feedbackBeforeFinishing.isEmpty && feedbackAfterFinishing == feedbackBeforeFinishing &&
           !feedbackAfterFinishing.contains("已调整暂存顺序"), "drag completion preserves reorder failure feedback")
    precondition(reorderShelf.tableView(reorderShelf.table, acceptDrop: info, row: originalIDs.count, dropOperation: .above),
           "internal reorder can succeed after restoring storage")
    dragPreview.ended?(.move)
    precondition(reorderShelf.feedbackText == "已调整暂存顺序" && store.shelf(reorderShelf.shelfID)!.items.map(\.id) == Array(originalIDs.reversed()),
           "only persisted internal reorder reports success")
    print("PASS shelf reorder write failure and recovery feedback")
}
let _ = NSApplication.shared
if CommandLine.arguments.contains("--offscreen-interactions") {
    precondition(NSApp.setActivationPolicy(.prohibited))
    let path = ProcessInfo.processInfo.environment["KEYLANE_SHELF_FIXTURE"] ?? ""
    precondition(path.hasPrefix("/private/tmp/KeylaneDropShelf."))
    precondition(Bundle.main.bundleIdentifier?.hasPrefix("org.keylane.test.drop-shelf.") == true)
    let root = URL(fileURLWithPath: path, isDirectory: true)
    let suite = "org.keylane.test.offscreen-interactions." + UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    let controller = DropShelfController(directory: root, preferences: prefs)
    let store = try DropShelfStore(directory: root.appendingPathComponent("OffscreenStorage", isDirectory: true))
    let id = try store.create()
    let panel = DropShelfWindow(id: id, store: store, controller: controller, dragEntry: true)
    let originalFrame = panel.frame
    let preview = DropShelfPreview(frame: .zero)
    var opened = 0
    var dragAttempts = 0
    preview.doubleClicked = { opened += 1 }
    preview.begin = { _ in dragAttempts += 1; return [] }
    func pointer(_ type: NSEvent.EventType, _ x: CGFloat) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: .init(x: x, y: 0), modifierFlags: [],
                           timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 2, pressure: 1)!
    }
    preview.mouseDown(with: pointer(.leftMouseDown, 0))
    preview.mouseDragged(with: pointer(.leftMouseDragged, 4))
    preview.mouseUp(with: pointer(.leftMouseUp, 4))
    precondition(opened == 1 && dragAttempts == 0)
    preview.mouseDown(with: pointer(.leftMouseDown, 0))
    preview.mouseDragged(with: pointer(.leftMouseDragged, 6))
    preview.mouseDragged(with: pointer(.leftMouseDragged, 8))
    preview.mouseUp(with: pointer(.leftMouseUp, 0))
    precondition(opened == 1 && dragAttempts == 1)
    print("PASS offscreen shelf pointer jitter and file drag threshold")

    func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    let badge = views(panel.contentView!).compactMap { $0 as? DropShelfLoadingView }.first!
    func hasVisibleFeedback(_ phrase: String) -> Bool {
        views(panel.contentView!).compactMap { $0 as? NSTextField }.contains {
            !$0.isHiddenOrHasHiddenAncestor && $0.stringValue.contains(phrase)
        }
    }
    precondition(panel.receivePromises([ShelfTestPromise("offscreen-failure.txt", fail: true, delay: 0.1)]))
    precondition(!badge.isHidden && !panel.showsDragEntry && panel.frame == originalFrame)
    precondition(!hasVisibleFeedback("正在接收") && !panel.feedbackText.contains("正在接收"))
    let deadline = Date().addingTimeInterval(3)
    while !badge.isHidden && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    precondition(badge.isHidden && hasVisibleFeedback("synthetic promise failure") && panel.frame == originalFrame)
    precondition(panel.receivePromises([ShelfTestPromise("offscreen-cancel.txt", delay: 0.3)]))
    precondition(!badge.isHidden && !hasVisibleFeedback("synthetic promise failure"))
    panel.cancelImports()
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    precondition(badge.isHidden && panel.frame == originalFrame && store.shelf(id)?.items.isEmpty == true)
    let first = ShelfTestPromise("offscreen-overlap-failure.txt", fail: true)
    let second = ShelfTestHeldPromise()
    precondition(panel.receivePromises([first]) && panel.receivePromises([second]))
    let firstPath = first.destination!.path
    let failureDeadline = Date().addingTimeInterval(3)
    while FileManager.default.fileExists(atPath: firstPath) && Date() < failureDeadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    precondition(!FileManager.default.fileExists(atPath: firstPath), "the failing batch must finish before the successful one")
    precondition(!badge.isHidden && panel.frame == originalFrame && store.shelf(id)?.items.isEmpty == true)
    try second.complete()
    let successDeadline = Date().addingTimeInterval(3)
    while !badge.isHidden && Date() < successDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    precondition(badge.isHidden && panel.frame == originalFrame)
    precondition(store.shelf(id)?.items.map(\.title) == second.names)
    precondition(hasVisibleFeedback("synthetic promise failure"), "a later successful batch must not erase an undisplayed error")
    print("PASS offscreen overlapping imports preserve the first error without resizing")
    let reorder = DropShelfWindow(id: try store.create(), store: store, controller: controller)
    try verifyReorderFeedback(on: reorder, store: store)
    ResourceCaches.setBackground(true)
    let imageShelfID = try store.create()
    let imagePath = root.appendingPathComponent("OffscreenThumbnail.png")
    func writeImage(width: Int, height: Int) throws {
        let image = NSImage(size: .init(width: width, height: height), flipped: false) { rect in
            NSColor.systemTeal.setFill(); rect.fill(); return true
        }
        try NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: imagePath)
    }
    try writeImage(width: 160, height: 100)
    try store.addFile(imagePath, to: imageShelfID)
    let imageShelf = DropShelfWindow(id: imageShelfID, store: store, controller: controller)
    imageShelf.toggleDetails()
    imageShelf.contentView!.layoutSubtreeIfNeeded()
    let grid = allFixtureViews(imageShelf.contentView!).compactMap { $0 as? DropShelfTable }.first!
    func firstPreview() -> DropShelfPreview {
        let row = grid.view(atColumn: 0, row: 0, makeIfNecessary: true) as! NSStackView
        return (row.arrangedSubviews[0] as! DropShelfTile).preview!
    }
    func waitForImage(_ item: DropShelfPreview, aspectRatio: CGFloat) {
        let deadline = Date().addingTimeInterval(3)
        func matches() -> Bool {
            guard let size = item.imageView.image?.size, size.height > 0 else { return false }
            return abs(size.width / size.height - aspectRatio) < 0.03
        }
        while !matches() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        precondition(matches(), "the rendered file preview must match the source aspect ratio")
    }
    let thumbnail = firstPreview()
    waitForImage(thumbnail, aspectRatio: 1.6)
    imageShelf.refreshFiles()
    precondition(firstPreview() === thumbnail, "unchanged polling must not replace the rendered tile")
    try writeImage(width: 80, height: 160)
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: imagePath.path)
    imageShelf.refreshFiles()
    waitForImage(firstPreview(), aspectRatio: 0.5)
    print("PASS offscreen thumbnail keeps unchanged tile and refreshes edited image")
    precondition(!panel.isVisible && !reorder.isVisible && !imageShelf.isVisible && !NSApp.isActive)
    prefs.removePersistentDomain(forName: suite)
    print("PASS offscreen file progress, error feedback, cancellation and unchanged frame")
    exit(0)
}
NSApp.setActivationPolicy(.regular)
NSApp.finishLaunching()
setbuf(stdout, nil)
let root = ProcessInfo.processInfo.environment["KEYLANE_SHELF_FIXTURE"].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? Bundle.main.bundleURL.deletingLastPathComponent()
precondition(root.path.hasPrefix("/private/tmp/KeylaneDropShelf") || root.path.hasPrefix("/tmp/KeylaneDropShelf"))
let fixtures = root.appendingPathComponent("Fixtures", isDirectory: true)
try FileManager.default.createDirectory(at: fixtures, withIntermediateDirectories: true)
let source = fixtures.appendingPathComponent("source.txt")
if !FileManager.default.fileExists(atPath: source.path) { try Data("Keylane synthetic shelf fixture\n".utf8).write(to: source) }
let destination = root.appendingPathComponent("Destination", isDirectory: true)
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
let image = NSImage(size: NSSize(width: 160, height: 100), flipped: false) { rect in
    NSColor.systemTeal.setFill(); rect.fill(); return true
}
let imageURL = fixtures.appendingPathComponent("fixture.png")
try NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: imageURL)
let html = "<html><body><h1>Synthetic drag fixture</h1><p draggable='true'>Keylane synthetic text</p><a href='https://example.invalid/shelf'>Synthetic link</a><p><img src='fixture.png' width='160' height='100'></p></body></html>"
try Data(html.utf8).write(to: fixtures.appendingPathComponent("index.html"))
precondition(Bundle.main.bundleIdentifier?.hasPrefix("org.keylane.test.drop-shelf.") == true)
let preferences = UserDefaults.standard
let registry = MenuBarRegistry(preferences: preferences)
let shelves = DropShelfController(directory: root.appendingPathComponent("Storage"), preferences: preferences)
shelves.start(registry: registry)
if CommandLine.arguments.contains("--watch-only") {
    try verifyWatcherHandoff()
    shelves.stop()
    registry.shutdown()
    print("PASS isolated watcher-to-visible-shelf integration")
    exit(0)
}
guard let window = shelves.create() else { fatalError("Shelf startup failed: " + shelves.error) }
window.setFrameOrigin(NSPoint(x: 150, y: 240))
window.title = "Keylane Shelf — Isolated Fixtures"
if CommandLine.arguments.contains("--dark") { window.appearance = NSAppearance(named: .darkAqua) }
if CommandLine.arguments.contains("--light") { window.appearance = NSAppearance(named: .aqua) }
func expect(_ value: @autoclosure () -> Bool, _ label: String) { precondition(value(), label); print("PASS " + label) }
func descendantViews(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendantViews) }
if !CommandLine.arguments.contains("--empty") {
expect(abs(window.frame.width - window.frame.height) < 1, "compact shelf is square: \(window.frame)")
expect(!window.styleMask.contains(.titled), "no standard titlebar or traffic lights")
let board = NSPasteboard(name: .init("org.keylane.test.shelf." + UUID().uuidString))
board.clearContents(); board.writeObjects([source as NSURL])
expect(window.receive(board), "named pasteboard accepts file reference")
expect(window.receive(board), "duplicate drop acknowledged")
expect(shelves.store!.shelf(window.shelfID)!.items.count == 1, "duplicate file adds no second item")
expect(FileManager.default.fileExists(atPath: source.path), "source remains in place")
board.clearContents(); board.writeObjects(["Synthetic text" as NSString])
expect(window.receive(board), "text accepted")
let png = NSPasteboardItem(); png.setData(try Data(contentsOf: imageURL), forType: .png)
board.clearContents(); board.writeObjects([png]); expect(window.receive(board), "image accepted")
let link = NSPasteboardItem(); link.setString("https://example.invalid", forType: .URL)
board.clearContents(); board.writeObjects([link]); expect(window.receive(board), "link accepted")
expect(shelves.store!.shelf(window.shelfID)!.items.count == 4, "all four kinds retained")
for (type, data) in [(NSPasteboard.PasteboardType.png, try Data(contentsOf: imageURL)), (.tiff, image.tiffRepresentation!)] {
    let imageShelf = shelves.create()!
    let imageInput = NSPasteboardItem(); imageInput.setData(data, forType: type)
    board.clearContents(); board.writeObjects([imageInput])
    expect(imageShelf.receive(board), "image representation imported: " + type.rawValue)
    let exported = imageShelf.tableView(NSTableView(), pasteboardWriterForRow: 0) as! NSPasteboardItem
    expect(exported.string(forType: .fileURL) != nil, "image export retains Finder file URL")
    expect(exported.data(forType: type) == data, "image export preserves original typed bytes: " + type.rawValue)
    let imageOnly = NSPasteboardItem(); imageOnly.setData(exported.data(forType: type)!, forType: type)
    board.clearContents(); board.writeObjects([imageOnly])
    expect(NSImage(pasteboard: board) != nil, "image-only consumer reads shelf export: " + type.rawValue)
    imageShelf.close()
}
let reopened = try KeylaneCore.DropShelfStore(directory: root.appendingPathComponent("Storage"))
expect(reopened.shelf(window.shelfID)!.items.count == 4, "cross-instance persistence")
let moved = fixtures.appendingPathComponent("renamed.txt")
try FileManager.default.moveItem(at: source, to: moved)
window.refreshFiles()
expect(shelves.store!.shelf(window.shelfID)!.items.first!.title == "renamed.txt", "bookmark follows rename")
try FileManager.default.moveItem(at: moved, to: source)
window.refreshFiles()
func drain(_ duration: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(duration)) }
func loadingBadge(in shelf: DropShelfWindow) -> DropShelfLoadingView {
    descendantViews(shelf.contentView!).compactMap { $0 as? DropShelfLoadingView }.first!
}
func hasVisibleReceivingText(in shelf: DropShelfWindow) -> Bool {
    descendantViews(shelf.contentView!).compactMap { $0 as? NSTextField }.contains {
        !$0.isHiddenOrHasHiddenAncestor && $0.stringValue.contains("正在接收")
    }
}
let emptyLoadingShelf = shelves.create(activate: false, dragEntry: true)!
let emptyLoadingFrame = emptyLoadingShelf.frame
expect(emptyLoadingShelf.receivePromises([ShelfTestPromise("loading-empty.txt", delay: 0.7)]),
       "empty drag shelf can enter file promise loading")
emptyLoadingShelf.contentView!.layoutSubtreeIfNeeded()
let emptyBadge = loadingBadge(in: emptyLoadingShelf)
let emptyCenter = emptyBadge.convert(NSPoint(x: emptyBadge.bounds.midX, y: emptyBadge.bounds.midY), to: nil)
expect(!emptyLoadingShelf.showsDragEntry && !emptyBadge.isHiddenOrHasHiddenAncestor &&
       descendantViews(emptyBadge).contains { $0 is NSProgressIndicator },
       "accepted empty drag uses a document progress badge instead of the entry prompt")
expect(emptyLoadingShelf.frame == emptyLoadingFrame && !hasVisibleReceivingText(in: emptyLoadingShelf)
       && abs(emptyCenter.x - emptyLoadingFrame.width / 2) < 1 && abs(emptyCenter.y - emptyLoadingFrame.height / 2) < 1,
       "empty loading badge is centered without a text footer or window resize")
emptyLoadingShelf.cancelImports()
expect(emptyBadge.isHidden && emptyLoadingShelf.frame == emptyLoadingFrame, "cancellation hides the badge without resizing")
emptyLoadingShelf.close()
let promiseDelegates = [ShelfTestPromise("promise-one.txt", delay: 0.4), ShelfTestPromise("promise-two.txt", delay: 0.1)]
let populatedLoadingFrame = window.frame
let priorFileCount = shelves.store!.shelf(window.shelfID)!.items.count
expect(window.receivePromises(promiseDelegates), "controlled asynchronous imports begin loading")
let populatedBadge = loadingBadge(in: window)
let populatedPreview = descendantViews(window.contentView!).compactMap { $0 as? DropShelfPreview }.first!
expect(!populatedBadge.isHidden && !populatedPreview.isHidden && populatedPreview.imageView.image != nil
       && !hasVisibleReceivingText(in: window) && window.frame == populatedLoadingFrame
       && shelves.store!.shelf(window.shelfID)!.items.count == priorFileCount,
       "loading overlays populated shelf content without replacing its preview or changing its frame")
for _ in 0..<100 where shelves.store!.shelf(window.shelfID)!.items.count < 6 { drain(0.05) }
expect(populatedBadge.isHidden && window.frame == populatedLoadingFrame, "successful completion restores normal preview without resizing")
expect(Array(shelves.store!.shelf(window.shelfID)!.items.suffix(2)).map(\.title) == ["promise-one.txt", "promise-two.txt"], "out-of-order promises preserve source order")
for (index, name) in ["promise-one.txt", "promise-two.txt"].enumerated() {
    let writer = window.tableView(NSTableView(), pasteboardWriterForRow: 4 + index) as! NSPasteboardItem
    let exported = URL(string: writer.string(forType: .fileURL)!)!
    expect(exported.lastPathComponent == name, "promised export URL keeps original filename: " + name)
}
let failing = ShelfTestPromise("failed.txt", fail: true)
expect(window.receivePromises([failing]), "failed import accepted asynchronously")
for _ in 0..<100 where !window.feedbackText.contains("synthetic promise failure") { drain(0.05) }
expect(window.feedbackText.contains("synthetic promise failure") && populatedBadge.isHidden && window.frame == populatedLoadingFrame,
       "provider failure replaces the spinner with an error without resizing")
expect(descendantViews(window.contentView!).compactMap { $0 as? NSTextField }.contains {
    !$0.isHiddenOrHasHiddenAncestor && $0.stringValue.contains("synthetic promise failure")
}, "provider failure feedback is still visibly displayed")
expect(shelves.store!.shelf(window.shelfID)!.items.count == 6, "failure adds no false file")
let slow = ShelfTestPromise("cancelled.txt", delay: 0.4)
expect(window.receivePromises([slow]), "cancelled import starts")
window.cancelImports(); drain(0.9)
expect(shelves.store!.shelf(window.shelfID)!.items.count == 6, "late cancelled callback cannot revive content")
let incoming = root.appendingPathComponent("Storage/Incoming")
expect((try? FileManager.default.contentsOfDirectory(atPath: incoming.path).isEmpty) == true, "finished and failed promise batches leave no residue")
let snapScreen = NSRect(x: -800, y: 40, width: 800, height: 600)
func snapCandidate(_ x: CGFloat, _ y: CGFloat) -> NSRect { NSRect(x: x, y: y, width: 210, height: 210) }
expect(DropShelfDock.target(for: snapCandidate(-830, 417), in: snapScreen) == nil, "a mostly visible shelf does not dock")
let leftDock = DropShelfDock.target(for: snapCandidate(-925, 417), in: snapScreen)!
expect(leftDock.frame(for: snapCandidate(-925, 417)).origin == NSPoint(x: -982, y: 417) && leftDock.edge.symbol == "chevron.right",
       "the exposed left strip has an inward-facing handle")
let snapSecondScreen = NSRect(x: 0, y: -60, width: 700, height: 650)
let rightDock = DropShelfDock.target(for: snapCandidate(630, 0), in: snapSecondScreen)!
expect(rightDock.frame(for: snapCandidate(630, 0)).minX == 672 && rightDock.edge.symbol == "chevron.left", "the opposite edge mirrors its handle")
expect(DropShelfDock.target(for: snapCandidate(-925, 417), in: snapScreen,
                           neighboring: [NSRect(x: -1600, y: 40, width: 800, height: 600)]) == nil,
       "the seam between displays does not dock a shelf")
let menuBarSafeArea = NSRect(x: -800, y: 40, width: 800, height: 562)
let highShelf = snapCandidate(-500, 555)
let topDock = DropShelfDock.target(for: highShelf, in: snapScreen, usable: menuBarSafeArea)!
expect(topDock.edge == .top && topDock.frame(for: highShelf).minY == menuBarSafeArea.maxY - DropShelfDock.strip,
       "top docking keeps the entire visible handle below a tall menu bar")

if let screen = window.screen {
    let moveShelf = shelves.create()!
    let area = screen.frame
    moveShelf.setFrameOrigin(NSPoint(x: area.midX - moveShelf.frame.width / 2, y: area.midY - moveShelf.frame.height / 2))
    moveShelf.contentView!.layoutSubtreeIfNeeded()
    let grabPoint = NSPoint(x: moveShelf.frame.width - 10, y: moveShelf.frame.height - 6)
    func shelfMouse(_ type: NSEvent.EventType, at point: NSPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                           windowNumber: moveShelf.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    let emptyPreview = descendantViews(moveShelf.contentView!).compactMap { $0 as? DropShelfPreview }.first!
    expect(moveShelf.dropOverlay.primaryMouseTarget(at: midpointInWindow(emptyPreview)) == nil,
           "an empty shelf preview is a window drag region")
    let start = moveShelf.frame.origin
    let mouse = moveShelf.convertPoint(toScreen: grabPoint)
    moveShelf.dropOverlay.mouseDown(with: shelfMouse(.leftMouseDown, at: grabPoint))
    let partlyOutside = NSPoint(x: mouse.x + area.minX - 40 - start.x, y: mouse.y)
    moveShelf.dropOverlay.mouseDragged(with: shelfMouse(.leftMouseDragged, at: moveShelf.convertPoint(fromScreen: partlyOutside)))
    expect(abs(moveShelf.frame.minX - area.minX + 40) < 0.5, "dragging the shelf handle can move the window beyond the screen")
    let pastThreshold = NSPoint(x: partlyOutside.x - 85, y: partlyOutside.y)
    moveShelf.dropOverlay.mouseDragged(with: shelfMouse(.leftMouseDragged, at: moveShelf.convertPoint(fromScreen: pastThreshold)))
    let releaseOrigin = moveShelf.frame.origin
    expect(abs(releaseOrigin.x - area.minX + 125) < 0.5 && moveShelf.dropOverlay.dock == nil,
           "crossing the threshold keeps following the pointer until mouse up")
    moveShelf.dropOverlay.mouseUp(with: shelfMouse(.leftMouseUp, at: moveShelf.convertPoint(fromScreen: pastThreshold)))
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        expect(moveShelf.frame.origin == releaseOrigin, "dock animation starts at the mouse-up position")
        drain(0.06)
        expect(moveShelf.frame.minX < releaseOrigin.x && moveShelf.frame.maxX > area.minX + 28,
               "dock animation moves through intermediate positions")
    }
    drain(0.3)
    expect(abs(moveShelf.frame.maxX - area.minX - 28) < 0.5 && moveShelf.dropOverlay.dock?.edge == .left,
           "animation ends with the shelf docked at the screen edge")
    let overlay = moveShelf.dropOverlay
    moveShelf.contentView!.layoutSubtreeIfNeeded()
    let arrow = overlay.subviews.compactMap { $0 as? NSImageView }.first!
    expect(overlay.underlying?.isHidden == true && !arrow.isHidden && arrow.image != nil &&
           abs(arrow.frame.midX - overlay.bounds.maxX + 14) < 0.5 && abs(arrow.frame.midY - overlay.bounds.midY) < 0.5,
           "the strip shows only a centered inward handle")
    let handlePoint = midpointInWindow(arrow)
    overlay.mouseDown(with: shelfMouse(.leftMouseDown, at: handlePoint))
    overlay.mouseUp(with: shelfMouse(.leftMouseUp, at: handlePoint))
    drain(0.3)
    expect(moveShelf.frame.minX >= area.minX && overlay.dock == nil && overlay.underlying?.isHidden == false && arrow.isHidden,
           "clicking the handle restores the whole shelf and its controls")
    moveShelf.toggleDetails()
    let movingGrab = NSPoint(x: moveShelf.frame.midX - moveShelf.frame.minX, y: moveShelf.frame.height - 6)
    let movingMouse = moveShelf.convertPoint(toScreen: movingGrab)
    overlay.mouseDown(with: shelfMouse(.leftMouseDown, at: movingGrab))
    let shiftedMouse = NSPoint(x: movingMouse.x + 50, y: movingMouse.y - 10)
    overlay.mouseDragged(with: shelfMouse(.leftMouseDragged, at: moveShelf.convertPoint(fromScreen: shiftedMouse)))
    overlay.mouseUp(with: shelfMouse(.leftMouseUp, at: moveShelf.convertPoint(fromScreen: shiftedMouse)))
    let movedFrame = moveShelf.frame
    drain(0.3)
    expect(moveShelf.frame == movedFrame && movedFrame.width == 420, "starting to move an expanding shelf finishes its resize without resetting the dragged position")
    moveShelf.toggleDetails(); drain(0.3)
    let usable = screen.visibleFrame
    moveShelf.setFrameOrigin(NSPoint(x: usable.maxX - moveShelf.frame.width, y: usable.maxY - moveShelf.frame.height))
    moveShelf.toggleDetails(); drain(0.3)
    expect(moveShelf.frame.maxY <= usable.maxY && moveShelf.frame.maxX <= usable.maxX,
           "expanding at the upper-right edge keeps the shelf controls within the visible screen")
    moveShelf.close()
}
let notchScreen = NSRect(x: 0, y: 0, width: 1440, height: 900)
let notchLeft = NSRect(x: 0, y: 862, width: 620, height: 38)
let notchRight = NSRect(x: 820, y: 862, width: 620, height: 38)
expect(ShelfNotchTarget.region(frame: notchScreen, topInset: 38, left: notchLeft, right: notchRight) == NSRect(x: 620, y: 850, width: 200, height: 50), "notch drop region uses the real housing gap and exposes a strip underneath")
expect(ShelfNotchTarget.region(frame: notchScreen, topInset: 0, left: nil, right: nil) == nil, "a display without a notch has no drop target")
let settingsSuite = UserDefaults(suiteName: "org.keylane.test.shelf-activation." + UUID().uuidString)!
let activationSettings = DropShelfController(directory: root, preferences: settingsSuite)
expect(!activationSettings.keyActivation && activationSettings.activationKey == .command && !activationSettings.dropToNotch,
       "modifier activation is opt-in, with Command as the initial key")
expect(!ShelfActivationKey.command.matches([]) && ShelfActivationKey.command.matches(.command),
       "Command activation requires holding Command")
expect(!ShelfActivationKey.command.matches(.option) && !ShelfActivationKey.command.matches([.option, .command]) &&
       !ShelfActivationKey.command.matches([.function, .command]),
       "another modifier or a combination does not trigger Command activation")
expect(ShelfActivationKey.shift.matches([.shift, .capsLock]) && !ShelfActivationKey.shift.matches(.command),
       "the selected modifier is required and Caps Lock does not affect matching")
activationSettings.keyActivation = true
activationSettings.shakeSensitivity = .high
activationSettings.defaultPosition = .bottomRight
activationSettings.ignoredApps["fixture.example"] = "Fixture"
let reread = DropShelfController(directory: root, preferences: settingsSuite)
expect(reread.keyActivation, "an explicitly enabled modifier activation setting persists")
expect(reread.shakeSensitivity == .high && reread.defaultPosition == .bottomRight && reread.ignoredApps["fixture.example"] == "Fixture", "saved sensitivity, location and ignored apps persist")
let emptyDragShelf = shelves.createForDrag()!
let populatedDragShelf = shelves.createForDrag()!
expect(emptyDragShelf.frame.intersection(window.frame).isEmpty &&
       populatedDragShelf.frame.intersection(window.frame).isEmpty &&
       populatedDragShelf.frame.intersection(emptyDragShelf.frame).isEmpty,
       "drag-triggered shelves avoid existing visible shelves and each other")
let crowded = NSRect(x: -420, y: -100, width: 420, height: 210)
let neighboring = NSRect(x: 0, y: -100, width: 420, height: 210)
let obstruction = NSRect(x: -420, y: -100, width: 210, height: 210)
expect(DropShelfController.dragShelfOrigin(near: NSPoint(x: -410, y: 0), in: [crowded], avoiding: [obstruction]) == NSPoint(x: -210, y: -100),
       "drag placement uses an exact-fit slot before leaving the pointer display")
expect(DropShelfController.dragShelfOrigin(near: NSPoint(x: -410, y: 0), in: [crowded, neighboring], avoiding: [crowded]) == NSPoint(x: 10, y: -100),
       "drag placement can use a neighboring display when the current display is full")
expect(DropShelfController.dragShelfOrigin(near: NSPoint(x: -410, y: 0), in: [crowded], avoiding: [crowded]) == nil,
       "drag cannot create an overlapping shelf when all available space is occupied")

try shelves.store!.addFile(source, to: populatedDragShelf.shelfID)
populatedDragShelf.refresh()
let manualEmptyShelf = shelves.create()!
shelves.finishDragActivation()
RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.25))
expect(!emptyDragShelf.isVisible, "unused drag-triggered empty shelf closes when drag ends")
expect(populatedDragShelf.isVisible, "populated drag-triggered shelf remains open")
expect(manualEmptyShelf.isVisible, "manually opened empty shelf is not auto-closed")
populatedDragShelf.close(); manualEmptyShelf.close()
do {
    let reorderShelf = shelves.create()!
    try verifyReorderFeedback(on: reorderShelf, store: shelves.store!)
    reorderShelf.close()
}
let glassButtons = descendantViews(window.contentView!).compactMap { $0 as? NSButton }.filter { $0.action == NSSelectorFromString("closeShelf") || $0.action == NSSelectorFromString("disclosureAction") }
expect(window.contentView is LauncherGlassView, "shelf uses the shared Launcher window glass at the root")
expect(glassButtons.count == 2 && glassButtons.allSatisfy { !$0.isBordered && $0.superview?.subviews.count == 2 }, "corner actions overlay the shared glass surface without a second bezel")
let compactCenter = NSPoint(x: window.frame.midX, y: window.frame.midY)
window.toggleDetails(); drain(0.06)
if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
    expect(window.frame.width > 210 && window.frame.width < 420, "expansion has intermediate animation frames")
}
drain(0.3)
expect(window.frame.width > window.frame.height, "expanded shelf uses the wide content layout")
expect(abs(window.frame.midX - compactCenter.x) < 1 && abs(window.frame.midY - compactCenter.y) < 1, "expansion preserves both center coordinates")
let modeButtons = descendantViews(window.contentView!).compactMap { $0 as? NSButton }.filter { $0.action == NSSelectorFromString("changeViewMode:") }
let listMode = modeButtons.first { $0.accessibilityLabel() == "列表" }!
let gridMode = modeButtons.first { $0.accessibilityLabel() == "网格" }!
listMode.performClick(nil)
window.contentView!.layoutSubtreeIfNeeded()
let visibleTable = descendantViews(window.contentView!).compactMap { $0 as? NSTableView }.first!
expect(listMode.state == .on && gridMode.state == .off && visibleTable.numberOfRows == 6, "list switch selects one segment and presents all shelf items")
expect(visibleTable.tableColumns[0].width > 300, "file list column fills the visible viewport")
expect(descendantViews(visibleTable).compactMap { $0 as? NSButton }.contains { $0.action == NSSelectorFromString("revealListItem:") }, "file rows expose the Finder action")
let firstListItem = visibleTable.view(atColumn: 0, row: 0, makeIfNecessary: true) as! DropShelfListItemView
firstListItem.layoutSubtreeIfNeeded()
func midpointInWindow(_ view: NSView) -> NSPoint {
    view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
}
expect(window.dropOverlay.primaryMouseTarget(at: midpointInWindow(firstListItem.arrangedSubviews[1])) === visibleTable,
       "dragging a list filename uses the native file drag source")
expect(window.dropOverlay.primaryMouseTarget(at: midpointInWindow(firstListItem.arrangedSubviews[2])) == nil,
       "empty space beside a list filename moves the shelf")

func fileClick(_ type: NSEvent.EventType, at point: NSPoint, on shelf: DropShelfWindow, count: Int = 2) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                      windowNumber: shelf.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
}
func clickFile(at point: NSPoint, on shelf: DropShelfWindow, count: Int = 2) {
    shelf.dropOverlay.mouseDown(with: fileClick(.leftMouseDown, at: point, on: shelf, count: count))
    shelf.dropOverlay.mouseUp(with: fileClick(.leftMouseUp, at: point, on: shelf, count: count))
}
func contextMenu(at point: NSPoint, on shelf: DropShelfWindow) -> NSMenu? {
    shelf.dropOverlay.menu(for: fileClick(.rightMouseDown, at: point, on: shelf, count: 1))
}
func contextTitles(_ menu: NSMenu?) -> [String] {
    menu?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? []
}
func verifyCollapsedContextScope() throws {
    let batchShelf = shelves.create()!
    let sampleDir = fixtures.appendingPathComponent("ContextScope", isDirectory: true)
    let copyDir = sampleDir.appendingPathComponent("Copies", isDirectory: true)
    let moveDir = sampleDir.appendingPathComponent("Moved", isDirectory: true)
    for dir in [copyDir, moveDir] {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    let samples = ["first.txt", "unrelated.txt", "last.txt"].map { sampleDir.appendingPathComponent($0) }
    for url in samples {
        try Data(url.lastPathComponent.utf8).write(to: url)
        try shelves.store!.addFile(url, to: batchShelf.shelfID)
    }
    batchShelf.refresh()
    let original = shelves.store!.shelf(batchShelf.shelfID)!.items
    let chosen = [original[0].id, original[2].id]
    let names = Set([samples[0].lastPathComponent, samples[2].lastPathComponent])
    let batchPreview = descendantViews(batchShelf.contentView!).compactMap { $0 as? DropShelfPreview }.first!
    func compactBatchMenu() -> NSMenu {
        batchShelf.contentView!.layoutSubtreeIfNeeded()
        return contextMenu(at: midpointInWindow(batchPreview.imageView), on: batchShelf)!
    }
    batchShelf.toggleDetails(); drain(0.25)
    batchShelf.table.selectRowIndexes(IndexSet([0, 2]), byExtendingSelection: false)
    batchShelf.toggleDetails(); drain(0.25)
    let selectedMenu = compactBatchMenu()
    expect(contextTitles(selectedMenu) == ["展开暂存内容", "所选文件操作"], "a collapsed partial selection does not offer whole-shelf actions")
    let chosenMenu = selectedMenu.items.first { $0.title == "所选文件操作" }!.submenu!
    func ids(_ title: String, in menu: NSMenu) -> [UUID] {
        (menu.items.first { $0.title == title }?.representedObject as? [UUID]) ?? []
    }
    for title in ["复制到…", "移动到…", "分享…"] {
        expect(ids(title, in: chosenMenu) == chosen, "collapsed batch action keeps the captured selection: " + title)
    }

    // Clearing the selection makes the intentionally named whole-shelf entry
    // available, but must not change an earlier menu's captured scope.
    batchShelf.toggleDetails(); drain(0.25)
    expect(batchShelf.table.selectedRowIndexes == IndexSet([0, 2]), "selection survives reopening")
    batchShelf.table.deselectAll(nil)
    batchShelf.toggleDetails(); drain(0.25)
    let entire = compactBatchMenu()
    expect(contextTitles(entire) == ["展开暂存内容", "整架文件操作"], "only an empty selection offers explicitly labeled whole-shelf actions")
    let entireMenu = entire.items.first { $0.title == "整架文件操作" }!.submenu!
    expect(ids("移动到…", in: entireMenu) == original.map(\.id), "explicit whole-shelf action includes all items")

    var shared: [URL] = []
    batchShelf.presentFileActions = { urls, page, _, _ in
        expect(page == "share", "share routes through the system presentation seam")
        shared = urls
    }
    chosenMenu.performActionForItem(at: chosenMenu.items.firstIndex { $0.title == "分享…" }!)
    expect(Set(shared.map(\.lastPathComponent)) == names, "sharing the saved menu sends only selected URLs to the test double")
    batchShelf.runTransfer(ids("复制到…", in: chosenMenu), to: copyDir, operation: .copy)
    for _ in 0..<80 where batchShelf.feedbackText != "已复制 2 项" { drain(0.05) }
    expect(batchShelf.feedbackText == "已复制 2 项" &&
           (try? Set(FileManager.default.contentsOfDirectory(atPath: copyDir.path))) == names,
           "copy of the saved menu has no unselected side effects")
    expect(samples.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }, "copy preserves all sources")

    batchShelf.runTransfer(ids("移动到…", in: chosenMenu), to: moveDir, operation: .move)
    for _ in 0..<80 where batchShelf.feedbackText != "已移动 2 项" { drain(0.05) }
    let persisted = try DropShelfStore(directory: shelves.store!.directory)
    let updated = persisted.shelf(batchShelf.shelfID)!.items
    expect(batchShelf.feedbackText == "已移动 2 项" &&
           (try? Set(FileManager.default.contentsOfDirectory(atPath: moveDir.path))) == names &&
           !FileManager.default.fileExists(atPath: samples[0].path) &&
           !FileManager.default.fileExists(atPath: samples[2].path),
           "move touches only the selected sources")
    let unrelated = try Data(contentsOf: samples[1])
    expect(unrelated == Data(samples[1].lastPathComponent.utf8) && updated[1] == original[1],
           "unselected file content and shelf reference remain unchanged")
    expect(updated[0].url?.deletingLastPathComponent().path == moveDir.path &&
           updated[2].url?.deletingLastPathComponent().path == moveDir.path,
           "only moved files have updated references persisted")
    batchShelf.close()
}
try verifyCollapsedContextScope()
if CommandLine.arguments.contains("--context-scope-only") {
    print("PASS focused collapsed context scope integration")
    exit(0)
}
let expectedFileOptions = ["打开", "打开方式…", "快速查看", "在 Finder 中显示", "显示信息",
                           "复制", "分享…", "复制到…", "移动到…", "从暂存架移除"]
var listOpened: [URL] = []
window.openFileURL = { url, complete in listOpened.append(url); complete(nil) }
window.table.selectRowIndexes(IndexSet(integer: 4), byExtendingSelection: false)
let listClickPoint = midpointInWindow(firstListItem.arrangedSubviews[1])
NSApp.postEvent(fileClick(.leftMouseUp, at: listClickPoint, on: window), atStart: true)
clickFile(at: listClickPoint, on: window)
expect(listOpened.map(\.lastPathComponent) == [source.lastPathComponent], "list double-click opens the clicked file, not a previous selection")
let listContext = contextMenu(at: listClickPoint, on: window)
expect(contextTitles(listContext) == expectedFileOptions, "list file context menu offers Finder-style file actions")
expect(contextMenu(at: midpointInWindow(firstListItem.arrangedSubviews[2]), on: window) == nil, "blank list space does not target a file")
window.table.selectRowIndexes(IndexSet(integer: 4), byExtendingSelection: false)
listContext?.performActionForItem(at: 0)
expect(listOpened.map(\.lastPathComponent) == [source.lastPathComponent, source.lastPathComponent],
       "context menu opens its original file even if selection changes")

gridMode.performClick(nil)
expect(gridMode.state == .on && listMode.state == .off, "switching back activates only the grid segment")
func hoverShelfButton(_ button: NSButton) {
    let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
    let event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
    window.dropOverlay.mouseMoved(with: event)
}
hoverShelfButton(gridMode)
expect((gridMode as? DropShelfHoverButton)?.isHovered == true, "overlay routes pointer highlight to the grid segment")
hoverShelfButton(listMode)
expect((gridMode as? DropShelfHoverButton)?.isHovered == false && (listMode as? DropShelfHoverButton)?.isHovered == true,
       "pointer entering another segment clears the previous hover")

window.collapseIfOutside(at: compactCenter)
expect(window.frame.width > window.frame.height, "inside click does not collapse shelf")
window.collapseIfOutside(at: NSPoint(x: window.frame.maxX + 20, y: window.frame.midY)); drain(0.3)
expect(abs(window.frame.width - window.frame.height) < 1, "outside click restores square shelf")
expect(abs(window.frame.midX - compactCenter.x) < 1 && abs(window.frame.midY - compactCenter.y) < 1, "collapse preserves both center coordinates")
let managed = try shelves.store!.create()
try shelves.store!.rename(managed, title: "Manager fixture")
try shelves.store!.addText("searchable payload token", to: managed)
try shelves.store!.addFile(source, to: managed)
shelves.searchShelves("payload token")
expect(shelves.managedShelves.map(\.id) == [managed], "manager searches nested content with all query terms")
expect(shelves.selectedShelfID == managed, "manager maintains a valid selection")
shelves.shelfFilter = "recent"
shelves.toggleManagedPin(managed)
expect(shelves.isShelfOpen(managed), "pinning a manager card opens its corresponding desktop shelf")
expect(shelves.selectedShelfID == nil, "pinning from the closed filter never leaves a hidden selection")
shelves.shelfFilter = "pinned"
expect(shelves.selectedShelf?.id == managed, "the fixed filter contains the desktop shelf")
shelves.toggleSelectedPin(); drain(0.25)
expect(!shelves.isShelfOpen(managed) && shelves.store!.shelf(managed)?.items.count == 2,
       "unpinning closes only the window and preserves its contents")
expect(shelves.selectedShelfID == nil, "the fixed filter drops a shelf as soon as its window closes")
shelves.shelfFilter = "recent"
shelves.openSelectedShelf()
expect(shelves.isShelfOpen(managed), "opening a saved card normally also activates its desktop status")
shelves.shelfFilter = "all"
shelves.renameManagedShelf(managed, title: "Renamed manager fixture")
expect(shelves.selectedShelf?.title == "Renamed manager fixture", "manager rename refreshes snapshots")
let emptySavedWindow = shelves.create()!
let emptySavedID = emptySavedWindow.shelfID
shelves.renameManagedShelf(emptySavedID, title: "Saved empty fixture")
shelves.toggleManagedPin(emptySavedID); drain(0.25)
expect(!shelves.isShelfOpen(emptySavedID), "unpinning a named empty shelf closes its window")
shelves.closeManagedShelf(managed); drain(0.25)
let afterClose = try DropShelfStore(directory: shelves.store!.directory)
expect(afterClose.shelf(emptySavedID)?.title == "Saved empty fixture", "a later window close and reopening the archive preserve a saved empty shelf")
shelves.removeManagedShelf(emptySavedID)
shelves.searchShelves("unmatched manager query")
expect(shelves.managedShelves.isEmpty && shelves.selectedShelfID == nil, "empty search clears stale selection")
shelves.searchShelves("")
shelves.selectedShelfID = managed
shelves.removeManagedShelf(managed)
expect(shelves.store!.shelf(managed) == nil, "manager removes the selected shelf record")
expect(FileManager.default.fileExists(atPath: source.path), "manager removal preserves source files")
shelves.shelfFilter = "all"
shelves.searchShelves("")
let placementIDs = try (0..<3).map { index -> UUID in
    let id = try shelves.store!.create()
    try shelves.store!.addText("A distinct placement shelf \(index)", to: id)
    return id
}
let preexistingFrames = NSApp.windows.compactMap { $0 as? DropShelfWindow }
    .filter { $0.isVisible && $0.controller === shelves }.map(\.frame)
shelves.launcherShown()
let openingOrder = shelves.managedShelves.map(\.id)
let activationOrder = [placementIDs[2], placementIDs[0], placementIDs[1]]
for id in activationOrder {
    shelves.toggleManagedPin(id)
    expect(shelves.managedShelves.map(\.id) == openingOrder, "pinning keeps every card in its position for this Launcher opening")
}
let placementWindows = NSApp.windows.compactMap { $0 as? DropShelfWindow }
    .filter { $0.isVisible && placementIDs.contains($0.shelfID) }
expect(placementWindows.count == placementIDs.count, "consecutive pins open each shelf once")
for (index, window) in placementWindows.enumerated() {
    let otherFrames = preexistingFrames + placementWindows.dropFirst(index + 1).map(\.frame)
    expect(otherFrames.allSatisfy { $0.intersection(window.frame).isEmpty },
           "newly pinned shelf avoids every already visible shelf")
}
placementWindows.first { $0.shelfID == placementIDs[0] }?.close()
shelves.endManagement()
shelves.beginManagement("")
expect(shelves.managedShelves.map(\.id) == openingOrder, "returning to the manager in the same Launcher keeps the original order")
shelves.toggleManagedPin(placementIDs[0])
expect(shelves.isShelfOpen(placementIDs[0]) && shelves.managedShelves.map(\.id) == openingOrder,
       "the same card can be pinned again without moving")
shelves.toggleManagedPin(placementIDs[0]); drain(0.25)
expect(shelves.managedShelves.map(\.id) == openingOrder, "unpinning keeps the card in the same position")
expect(!shelves.isShelfOpen(placementIDs[0]) && shelves.isShelfOpen(placementIDs[1]) && shelves.isShelfOpen(placementIDs[2]),
       "desktop close and reopening management reflect each window independently")
shelves.launcherHidden(); shelves.launcherShown()
expect(Array(shelves.managedShelves.prefix(3).map(\.id)) == [placementIDs[0], placementIDs[1], placementIDs[2]],
       "the next Launcher opening applies actual use order without promoting closes")
let newDuringSession = try shelves.store!.create()
expect(shelves.managedShelves.last?.id == newDuringSession, "new shelves append without displacing current card positions")
try shelves.store!.deleteShelf(newDuringSession)
shelves.launcherHidden()
for id in placementIDs { shelves.removeManagedShelf(id) }
do {
    let originalScreenshots = shelves.screenshotGroupingSeconds
    let originalDownloads = shelves.downloadGroupingSeconds
    shelves.screenshotGroupingSeconds = 60
    shelves.downloadGroupingSeconds = 20
    defer {
        shelves.screenshotGroupingSeconds = originalScreenshots
        shelves.downloadGroupingSeconds = originalDownloads
    }
    let files = try (0..<7).map { index -> URL in
        let url = fixtures.appendingPathComponent("automatic-shelf-\(index).txt")
        try Data("Synthetic automatic import".utf8).write(to: url)
        return url
    }
    func importFile(_ index: Int, from source: DropShelfController.AutomaticSource, at time: TimeInterval) -> UUID {
        expect(shelves.addAutomaticFiles([files[index]], source: source, now: time), "automatic import succeeds")
        return shelves.store!.shelves.first!.id
    }
    let occupied = NSApp.windows.compactMap { $0 as? DropShelfWindow }
        .filter { $0.isVisible && $0.controller === shelves }.map(\.frame)
    let shot = importFile(0, from: .screenshot, at: 100)
    let download = importFile(1, from: .download, at: 150)
    expect(shot != download, "screenshots and downloads use independent shelves")
    expect(importFile(2, from: .screenshot, at: 160) == shot, "equal to the timeout still joins the existing shelf")
    let laterDownload = importFile(3, from: .download, at: 171)
    expect(laterDownload != download && laterDownload != shot, "download uses its own shorter timeout")
    expect(importFile(4, from: .screenshot, at: 215) == shot, "timeout rolls forward from the last successful import")
    expect(shelves.store!.shelf(shot)?.items.count == 3, "all three screenshots share one shelf")
    let laterShot = importFile(5, from: .screenshot, at: 276)
    expect(laterShot != shot, "screenshot after a gap longer than the timeout starts a new shelf")
    let ids = [shot, download, laterDownload, laterShot]
    let panels = NSApp.windows.compactMap { $0 as? DropShelfWindow }
        .filter { $0.isVisible && ids.contains($0.shelfID) }
    expect(panels.count == ids.count, "automatic imports make their new shelves visible where space permits")
    for (index, panel) in panels.enumerated() {
        let others = occupied + panels.dropFirst(index + 1).map(\.frame)
        expect(others.allSatisfy { $0.intersection(panel.frame).isEmpty },
               "automatic windows avoid existing shelves and each other")
    }
    panels.first { $0.shelfID == laterShot }?.close()
    let afterClose = importFile(6, from: .screenshot, at: 280)
    expect(afterClose != laterShot, "closing a shelf ends its automatic grouping session")
    for id in ids + [afterClose] { shelves.removeManagedShelf(id) }
}
let navigationFixtureIDs = try (0..<5).map { _ in try shelves.store!.create() }
for id in navigationFixtureIDs { try shelves.store!.rename(id, title: "grid-navigation-token") }
shelves.searchShelves("grid-navigation-token")
let gridOrder = shelves.managedShelves.map(\.id)
shelves.managementGridColumns = 3
shelves.selectedShelfID = gridOrder[1]
shelves.moveShelf(1, vertical: true)
expect(shelves.selectedShelfID == gridOrder[4], "down moves to the same grid column")
shelves.moveShelf(-1)
expect(shelves.selectedShelfID == gridOrder[3], "left moves to the adjacent card")
for id in navigationFixtureIDs { try shelves.store!.deleteShelf(id) }
shelves.managementGridColumns = 1
shelves.beginManagement("")
shelves.pendingRemoval = shelves.selectedShelf
shelves.pendingRename = shelves.selectedShelf
shelves.endManagement()
expect(!shelves.managementActive && shelves.pendingRemoval == nil && shelves.pendingRename == nil, "leaving manager clears drafts and preview activation")
let deletionRegistry = MenuBarRegistry(preferences: preferences)
let deletionController = DropShelfController(directory: root.appendingPathComponent("DeletionStorage"), preferences: preferences)
deletionController.start(registry: deletionRegistry)
let deletionStore = deletionController.store!
var savedHistory = Set<UUID>()
for index in 0..<10 {
    let id = try deletionStore.create()
    try deletionStore.addText("history \(index)", to: id)
    try deletionStore.trimHistory()
    savedHistory.insert(id)
}
let removedWindow = deletionController.create()!
try deletionStore.addFile(source, to: removedWindow.shelfID)
removedWindow.refresh()
expect(removedWindow.receivePromises([ShelfTestPromise("removed-pending.txt", delay: 0.4)]), "open shelf deletion starts with a pending import")
deletionController.removeManagedShelf(removedWindow.shelfID)
expect(!removedWindow.isVisible && deletionStore.shelf(removedWindow.shelfID) == nil, "manager deletion closes and removes the open shelf")
expect(Set(deletionStore.shelves.map(\.id)) == savedHistory, "deleting an open populated shelf preserves all ten unrelated history records")
drain(0.9)
expect(Set(deletionStore.shelves.map(\.id)) == savedHistory, "late import cannot revive the deleted shelf or evict history")
expect((try? FileManager.default.contentsOfDirectory(atPath: deletionStore.directory.appendingPathComponent("Incoming").path).isEmpty) == true, "deleted shelf import leaves no batch residue")
expect(FileManager.default.fileExists(atPath: source.path), "deleting an open shelf preserves its external source")
let restoredDeletionStore = try KeylaneCore.DropShelfStore(directory: deletionStore.directory)
expect(Set(restoredDeletionStore.shelves.map(\.id)) == savedHistory, "all ten history records survive reload after open shelf deletion")
deletionController.stop(); deletionRegistry.shutdown()
let restrictedParent = fixtures.appendingPathComponent("Restricted", isDirectory: true)
try FileManager.default.createDirectory(at: restrictedParent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
let restrictedFile = restrictedParent.appendingPathComponent("retained.txt")
try Data("permission fixture".utf8).write(to: restrictedFile)
let permissionWindow = shelves.create()!
try shelves.store!.addFile(restrictedFile, to: permissionWindow.shelfID)
try shelves.store!.pin(permissionWindow.shelfID, value: true)
permissionWindow.refresh()
let permissionItem = shelves.store!.shelf(permissionWindow.shelfID)!.items.first!
let initialPermissionFeedback = permissionWindow.feedbackText
var deniedBooleanCheck = false
var deniedInspectionCode: Int?
var retainedInaccessibleReference = false
var inaccessibleFeedback = ""
var retainedInaccessibleArchive = false
do {
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: restrictedParent.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: restrictedParent.path) }
    deniedBooleanCheck = !FileManager.default.fileExists(atPath: restrictedFile.path)
    do { _ = try FileManager.default.attributesOfItem(atPath: restrictedFile.path) }
    catch { deniedInspectionCode = (error as NSError).code }
    permissionWindow.refreshFiles()
    retainedInaccessibleReference = shelves.store!.shelf(permissionWindow.shelfID)?.items.map(\.id) == [permissionItem.id]
    inaccessibleFeedback = permissionWindow.feedbackText
    let inaccessibleReload = try KeylaneCore.DropShelfStore(directory: root.appendingPathComponent("Storage"))
    retainedInaccessibleArchive = inaccessibleReload.shelf(permissionWindow.shelfID)?.pinned == true && inaccessibleReload.shelf(permissionWindow.shelfID)?.items.map(\.id) == [permissionItem.id]
}
// Restore permissions before assertions, including when a regression aborts this executable.
expect(deniedBooleanCheck, "permission fixture reproduces ambiguous false existence result")
expect(deniedInspectionCode == NSFileReadNoPermissionError, "error-aware check distinguishes permission denial")
expect(retainedInaccessibleReference, "permission failure retains the pinned shelf reference")
expect(inaccessibleFeedback != initialPermissionFeedback && !inaccessibleFeedback.contains("已从暂存架移除"), "permission failure reports feedback without claiming removal")
expect(retainedInaccessibleArchive, "pinned reference persists across reload while inaccessible")
permissionWindow.refreshFiles()
expect(shelves.store!.shelf(permissionWindow.shelfID)?.items.map(\.id) == [permissionItem.id], "restored permissions keep the original reference")
let recoveredData = try Data(contentsOf: shelves.store!.resolve(permissionItem)!)
expect(recoveredData == Data("permission fixture".utf8), "restored pinned file remains readable")
try FileManager.default.removeItem(at: restrictedFile)
permissionWindow.refreshFiles()
expect(shelves.store!.shelf(permissionWindow.shelfID)?.items.isEmpty == true, "definite file deletion removes only the missing reference")
expect(permissionWindow.feedbackText.contains("已从暂存架移除"), "definite deletion reports removal")
permissionWindow.close()
let transferSource = shelves.create()!
let transferDestination = shelves.create()!
let fullText = String(repeating: "sample ", count: 20) + "internal-transfer-search-token"
let fullLink = "https://example.invalid/internal-transfer-link"
try shelves.store!.addText(fullText, to: transferSource.shelfID)
try shelves.store!.addText(fullLink, link: true, to: transferSource.shelfID)
transferSource.refresh()
for row in 0..<2 {
    let writer = transferSource.tableView(NSTableView(), pasteboardWriterForRow: row) as! NSPasteboardItem
    expect(writer.string(forType: .fileURL) != nil, "internal text/link writer still supplies external file representation")
    board.clearContents(); board.writeObjects([writer])
    expect(transferDestination.receive(board), "internal text/link transfer accepted")
    expect(transferDestination.receive(board), "repeated internal transfer acknowledged")
    expect(transferSource.receive(board), "same-shelf text/link paste acknowledged as duplicate")
}
let transferred = shelves.store!.shelf(transferDestination.shelfID)!.items
expect(transferred.map(\.kind) == [.text, .link] && transferred.map(\.value) == [fullText, fullLink], "internal transfers preserve content kinds and complete values")
expect(shelves.store!.shelf(transferSource.shelfID)!.items.count == 2, "same-shelf paste creates no generated file duplicate")
for (row, value) in [fullText, fullLink].enumerated() {
    let writer = transferDestination.tableView(NSTableView(), pasteboardWriterForRow: row) as! NSPasteboardItem
    expect(writer.string(forType: .string) == value, "transferred content can be copied again as its original string")
    if row == 1 { expect(writer.string(forType: .URL) == value, "transferred link can be copied again as URL") }
}
shelves.searchShelves("internal-transfer-search-token")
expect(shelves.managedShelves.contains { $0.id == transferDestination.shelfID }, "manager searches full transferred content beyond title preview")
shelves.searchShelves("")
let transferReload = try KeylaneCore.DropShelfStore(directory: root.appendingPathComponent("Storage"))
expect(transferReload.shelf(transferDestination.shelfID)?.items.map(\.value) == [fullText, fullLink], "transferred native content persists across reload")
let externalMixed = NSPasteboardItem()
externalMixed.setString(source.absoluteString, forType: .fileURL); externalMixed.setString("external description", forType: .string)
board.clearContents(); board.writeObjects([externalMixed])
expect(transferDestination.receive(board), "external mixed representation accepted")
expect(shelves.store!.shelf(transferDestination.shelfID)?.items.last?.kind == .file, "external mixed input still prefers its file URL")
transferSource.close(); transferDestination.close()

let gridWindow = shelves.create()!
for name in ["first", "second", "third"] { try shelves.store!.addText(name, to: gridWindow.shelfID) }
gridWindow.refresh(); gridWindow.toggleDetails()
gridWindow.contentView!.layoutSubtreeIfNeeded()
let nativeGrid = descendantViews(gridWindow.contentView!).compactMap { $0 as? DropShelfTable }.first!
let gridRowView = nativeGrid.view(atColumn: 0, row: 0, makeIfNecessary: true)!
gridRowView.layoutSubtreeIfNeeded()
let tiles = descendantViews(gridRowView).compactMap { $0 as? DropShelfTile }
expect(tiles.count == 3, "grid mounts three selectable tiles")
let deleteKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: gridWindow.windowNumber, context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)!
let gridIDs = shelves.store!.shelf(gridWindow.shelfID)!.items.map(\.id)
nativeGrid.keyDown(with: deleteKey)
expect(shelves.store!.shelf(gridWindow.shelfID)!.items.map(\.id) == gridIDs, "Delete without grid item selection preserves every item")
gridWindow.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
expect(!gridWindow.tableView(nativeGrid, shouldSelectRow: 0) && gridWindow.table.selectedRowIndexes.isEmpty, "native grid row interaction clears stale item selection without selecting a row")
nativeGrid.keyDown(with: deleteKey)
expect(shelves.store!.shelf(gridWindow.shelfID)!.items.map(\.id) == gridIDs, "Delete after grid background interaction does not clear the shelf")
gridWindow.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
let tile = tiles[1]
let label = tile.arrangedSubviews[1]
let labelPoint = NSPoint(x: label.bounds.midX, y: label.bounds.midY)
let hit = tile.hitTest(label.convert(labelPoint, to: tile.superview))
expect(hit === tile.preview, "filename hit testing routes to its own tile selection handler")
let click = NSEvent.mouseEvent(with: .leftMouseDown, location: label.convert(labelPoint, to: nil), modifierFlags: [], timestamp: 0, windowNumber: gridWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
hit!.mouseDown(with: click)
expect(gridWindow.table.selectedRowIndexes == IndexSet(integer: 1), "filename interaction replaces stale list selection with the clicked item")
nativeGrid.keyDown(with: deleteKey)
expect(shelves.store!.shelf(gridWindow.shelfID)!.items.map(\.id) == [gridIDs[0], gridIDs[2]], "Delete removes only the filename-selected tile")
gridWindow.close()
ResourceCaches.setBackground(true)
let screenshotShelf = shelves.create()!
for index in 1...4 {
    let url = fixtures.appendingPathComponent("Screenshot-\(index).png")
    try FileManager.default.copyItem(at: imageURL, to: url)
    board.clearContents(); board.writeObjects([url as NSURL])
    expect(screenshotShelf.receive(board, isDrag: true), "expanded preview fixture imports a PNG through the drag receiver")
}
screenshotShelf.refresh(); screenshotShelf.toggleDetails(); drain(0.3)
screenshotShelf.contentView!.layoutSubtreeIfNeeded()
let screenshotGrid = descendantViews(screenshotShelf.contentView!).compactMap { $0 as? DropShelfTable }.first!
let screenshotRow = screenshotGrid.view(atColumn: 0, row: 0, makeIfNecessary: true) as! NSStackView
let screenshotLastRow = screenshotGrid.view(atColumn: 0, row: 1, makeIfNecessary: true) as! NSStackView
let lastFileTile = screenshotLastRow.arrangedSubviews[0] as! DropShelfTile
let finderTile = screenshotLastRow.arrangedSubviews[1] as! DropShelfTile
let finderButton = finderTile.subviews.compactMap { $0 as? NSButton }.first!
expect(screenshotGrid.numberOfRows == 2 && finderButton.accessibilityLabel() == "在 Finder 中显示", "four files put the Finder action in the fifth grid position")
screenshotLastRow.layoutSubtreeIfNeeded()
func centerY(_ view: NSView) -> CGFloat {
    view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: screenshotLastRow).y
}
expect(abs(centerY(lastFileTile.preview!.imageView) - centerY(finderTile.arrangedSubviews[0])) < 0.5 &&
       abs(centerY(lastFileTile.arrangedSubviews[1]) - centerY(finderTile.arrangedSubviews[1])) < 0.5,
       "Finder symbol and title align with the neighboring file thumbnail and filename")
let finderLabel = finderTile.arrangedSubviews[1]
let finderLabelPoint = finderLabel.convert(NSPoint(x: finderLabel.bounds.midX, y: finderLabel.bounds.midY), to: nil)
expect(screenshotShelf.dropOverlay.forwardedView(at: finderLabelPoint) === finderButton, "the Finder label remains clickable")
let screenshotPreview = (screenshotRow.arrangedSubviews[0] as! DropShelfTile).preview!
func hasScreenshotAspectRatio() -> Bool {
    guard let size = screenshotPreview.imageView.image?.size, size.height > 0 else { return false }
    return abs(size.width / size.height - 1.6) < 0.03
}
for _ in 0..<40 where !hasScreenshotAspectRatio() { drain(0.05) }
expect(hasScreenshotAspectRatio(), "an expanded PNG file tile loads the image thumbnail with its original aspect ratio")
let screenshotPoint = midpointInWindow(screenshotPreview.imageView)
expect(screenshotShelf.dropOverlay.primaryMouseTarget(at: screenshotPoint) === screenshotPreview,
       "dragging the visible screenshot uses the file drag source")
var gridOpened: [URL] = []
screenshotShelf.openFileURL = { url, complete in gridOpened.append(url); complete(nil) }
let previewTile = screenshotRow.arrangedSubviews[0] as! DropShelfTile
let screenshotLabel = midpointInWindow(previewTile.arrangedSubviews[1])
clickFile(at: screenshotLabel, on: screenshotShelf, count: 1)
expect(gridOpened.isEmpty, "a single grid click selects without opening")
clickFile(at: screenshotLabel, on: screenshotShelf)
expect(gridOpened.map(\.lastPathComponent) == ["Screenshot-1.png"], "grid filename double-click opens only its own file")
clickFile(at: screenshotPoint, on: screenshotShelf)
expect(gridOpened.count == 2, "the grid thumbnail is also an open target")
let shiftedLabel = NSPoint(x: screenshotLabel.x + 3, y: screenshotLabel.y + 2)
screenshotShelf.dropOverlay.mouseDown(with: fileClick(.leftMouseDown, at: screenshotLabel, on: screenshotShelf))
screenshotShelf.dropOverlay.mouseDragged(with: fileClick(.leftMouseDragged, at: shiftedLabel, on: screenshotShelf))
screenshotShelf.dropOverlay.mouseUp(with: fileClick(.leftMouseUp, at: shiftedLabel, on: screenshotShelf))
expect(gridOpened.count == 3, "grid filename double-click survives small pointer movement")

expect(contextTitles(contextMenu(at: screenshotLabel, on: screenshotShelf)) == expectedFileOptions,
       "grid file name routes to the item context menu")
screenshotShelf.table.selectRowIndexes(IndexSet([0, 1]), byExtendingSelection: false)
let multiFileMenu = contextMenu(at: screenshotLabel, on: screenshotShelf)!
let expectedFileIDs = Array(shelves.store!.shelf(screenshotShelf.shelfID)!.items.prefix(2)).map(\.id)
let multiFileActions = ["打开方式…", "分享…", "复制到…", "移动到…"]
for title in multiFileActions {
    expect(multiFileMenu.items.first(where: { $0.title == title })?.representedObject as? [UUID] == expectedFileIDs,
           "multi-file action binds the exact chosen IDs: " + title)
}
expect(screenshotShelf.table.selectedRowIndexes == IndexSet([0, 1]), "right-click on a selected file preserves the batch selection")


let compactOpenShelf = shelves.create()!
try shelves.store!.addFile(source, to: compactOpenShelf.shelfID)
compactOpenShelf.refresh(); drain(0.25)
compactOpenShelf.contentView!.layoutSubtreeIfNeeded()
let compactFilePreview = descendantViews(compactOpenShelf.contentView!).compactMap { $0 as? DropShelfPreview }.first!
let compactOpenPoint = midpointInWindow(compactFilePreview.imageView)
var compactOpened: [URL] = []
compactOpenShelf.openFileURL = { url, complete in compactOpened.append(url); complete(nil) }
clickFile(at: compactOpenPoint, on: compactOpenShelf)
expect(compactOpened.map(\.lastPathComponent) == [source.lastPathComponent], "compact single file opens from its thumbnail")
expect(contextTitles(contextMenu(at: compactOpenPoint, on: compactOpenShelf)) == expectedFileOptions,
       "compact single file has a context menu")
let originalBegin = compactFilePreview.begin
var compactDragAttempts = 0
compactFilePreview.begin = { _ in compactDragAttempts += 1; return [] }
func moveDuringCompactClick(count: Int, offsets: [NSPoint], release: NSPoint) {
    func pointForOffset(_ offset: NSPoint) -> NSPoint {
        NSPoint(x: compactOpenPoint.x + offset.x, y: compactOpenPoint.y + offset.y)
    }
    compactOpenShelf.dropOverlay.mouseDown(with: fileClick(.leftMouseDown, at: compactOpenPoint, on: compactOpenShelf, count: count))
    for offset in offsets {
        compactOpenShelf.dropOverlay.mouseDragged(with: fileClick(.leftMouseDragged, at: pointForOffset(offset), on: compactOpenShelf, count: count))
    }
    compactOpenShelf.dropOverlay.mouseUp(with: fileClick(.leftMouseUp, at: pointForOffset(release), on: compactOpenShelf, count: count))
}
moveDuringCompactClick(count: 1, offsets: [.init(x: 2, y: 1)], release: .zero)
expect(compactOpened.count == 1 && compactDragAttempts == 0, "first-click jitter neither opens nor begins dragging")
moveDuringCompactClick(count: 2, offsets: [.init(x: 2, y: 1), .init(x: 4, y: 2)], release: .init(x: 4, y: 2))
expect(compactOpened.count == 2 && compactDragAttempts == 0, "double-click survives multiple subthreshold drag events")
moveDuringCompactClick(count: 2, offsets: [.init(x: 3, y: 0), .init(x: 6, y: 0), .init(x: 8, y: 0)], release: .zero)
expect(compactOpened.count == 2 && compactDragAttempts == 1, "crossing the drag threshold begins once and returning cannot reopen the file")
moveDuringCompactClick(count: 1, offsets: [.init(x: 9, y: 0)], release: .zero)
expect(compactDragAttempts == 2 && compactOpened.count == 2, "an intentional drag still works from the first press")
compactFilePreview.begin = originalBegin
try shelves.store!.addFile(imageURL, to: compactOpenShelf.shelfID)
compactOpenShelf.refresh()
compactOpenShelf.contentView!.layoutSubtreeIfNeeded()
let compactStackPoint = midpointInWindow(compactFilePreview.imageView)
expect(contextTitles(contextMenu(at: compactStackPoint, on: compactOpenShelf)) == ["展开暂存内容", "整架文件操作"],
       "unselected file stack puts all-file actions in a clearly labeled submenu")
clickFile(at: compactStackPoint, on: compactOpenShelf)
drain(0.25)
expect(compactOpenShelf.frame.width > DropShelfWindow.compactSize.width && compactOpened.count == 2,
       "double-clicking a compact stack opens details rather than launching multiple files")
compactOpenShelf.close()

let assetActionShelf = shelves.create()!
try shelves.store!.addAsset(Data(contentsOf: imageURL), name: "fixture.png", kind: .image, to: assetActionShelf.shelfID)
assetActionShelf.refresh()
assetActionShelf.contentView!.layoutSubtreeIfNeeded()
let assetActionPreview = descendantViews(assetActionShelf.contentView!).compactMap { $0 as? DropShelfPreview }.first!
let assetActions = contextTitles(contextMenu(at: midpointInWindow(assetActionPreview.imageView), on: assetActionShelf))
expect(assetActions.contains("复制到…") && assetActions.contains("分享…") && !assetActions.contains("移动到…"),
       "private shelf assets can be copied or shared but cannot be moved out of storage")
assetActionShelf.close()
let screenshotTile = screenshotRow.arrangedSubviews[0]
let gridPadding = screenshotTile.convert(NSPoint(x: screenshotTile.bounds.minX + 2, y: screenshotTile.bounds.midY), to: nil)
expect(screenshotShelf.dropOverlay.primaryMouseTarget(at: gridPadding) == nil,
       "padding beside the thumbnail moves the shelf")
screenshotShelf.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
func clickScreenshotPadding(_ type: NSEvent.EventType) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: gridPadding, modifierFlags: [], timestamp: 0,
                      windowNumber: screenshotShelf.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
}
screenshotShelf.dropOverlay.mouseDown(with: clickScreenshotPadding(.leftMouseDown))
screenshotShelf.dropOverlay.mouseUp(with: clickScreenshotPadding(.leftMouseUp))
expect(screenshotShelf.table.selectedRowIndexes.isEmpty, "clicking grid padding through the real overlay clears the old file selection")

expect(screenshotShelf.dropOverlay.primaryMouseTarget(at: finderLabelPoint) === finderButton,
       "the Finder control still keeps its click action")

// This fixture stays on the background resource budget (no persistent grid thumbnails).
// An unchanged poll must keep the rendered tile alive rather than relying on a cache hit.
screenshotShelf.refreshFiles()
screenshotShelf.contentView!.layoutSubtreeIfNeeded()
let unchangedRow = screenshotGrid.view(atColumn: 0, row: 0, makeIfNecessary: true) as! NSStackView
let unchangedPreview = (unchangedRow.arrangedSubviews[0] as! DropShelfTile).preview!
expect(unchangedPreview === screenshotPreview && abs(unchangedPreview.imageView.image!.size.width /
       unchangedPreview.imageView.image!.size.height - 1.6) < 0.03,
       "unchanged reference polling preserves the rendered grid tile and its decoded thumbnail")

let changedImage = NSImage(size: NSSize(width: 80, height: 160), flipped: false) { rect in
    NSColor.systemOrange.setFill(); rect.fill(); return true
}
let changedFile = fixtures.appendingPathComponent("Screenshot-1.png")
try NSBitmapImageRep(data: changedImage.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: changedFile)
try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: changedFile.path)
screenshotShelf.refreshFiles()
screenshotShelf.contentView!.layoutSubtreeIfNeeded()
let changedRow = screenshotGrid.view(atColumn: 0, row: 0, makeIfNecessary: true) as! NSStackView
let changedPreview = (changedRow.arrangedSubviews[0] as! DropShelfTile).preview!
func hasChangedThumbnail() -> Bool {
    guard let size = changedPreview.imageView.image?.size, size.height > 0 else { return false }
    return abs(size.width / size.height - 0.5) < 0.03
}
for _ in 0..<40 where !hasChangedThumbnail() { drain(0.05) }
expect(hasChangedThumbnail(), "polling still refreshes the thumbnail after a real source edit")

let currentGridRow = screenshotGrid.view(atColumn: 0, row: 0, makeIfNecessary: true) as! NSStackView
currentGridRow.layoutSubtreeIfNeeded()
let currentTile = currentGridRow.arrangedSubviews[0] as! DropShelfTile
let removalMenu = contextMenu(at: midpointInWindow(currentTile.arrangedSubviews[1]), on: screenshotShelf)!
let removalIndex = removalMenu.items.firstIndex { $0.title == "从暂存架移除" }!
removalMenu.performActionForItem(at: removalIndex)
expect(shelves.store!.shelf(screenshotShelf.shelfID)!.items.count == 3
       && FileManager.default.fileExists(atPath: fixtures.appendingPathComponent("Screenshot-1.png").path),
       "context removal affects only the clicked shelf record and leaves the source file")
screenshotShelf.close()
ResourceCaches.setBackground(true)
let collisionWindow = shelves.create()!
let collisionProviders = [
    ShelfTestPromise("invoice.pdf", delay: 0.3, contents: "first"),
    ShelfTestPromise("invoice.pdf", fail: true),
    ShelfTestPromise("invoice.pdf", contents: "second", overwrite: true),
    ShelfTestPromise("invoice.pdf", contents: "third")
]
expect(collisionWindow.receivePromises(collisionProviders), "same-name promise batch begins")
expect(collisionProviders.allSatisfy { $0.destination != nil }, "every receiver is registered synchronously before acceptance returns")
for _ in 0..<100 where shelves.store!.shelf(collisionWindow.shelfID)!.items.count < 3 { drain(0.05) }
let collisionItems = shelves.store!.shelf(collisionWindow.shelfID)!.items
expect(collisionItems.count == 3 && collisionItems.allSatisfy { $0.title == "invoice.pdf" }, "same-name successes survive partial failure with original names")
let collisionData = try collisionItems.map { try String(contentsOf: shelves.store!.resolve($0)!, encoding: .utf8) }
expect(collisionData == ["first", "second", "third"], "same-name promises never overwrite earlier bytes and retain source order")
expect(Set(collisionProviders.compactMap(\.destination)).count == 1 && collisionProviders.allSatisfy { $0.destination != nil }, "all receivers use the same AppKit destination")
expect(collisionWindow.feedbackText.contains("synthetic promise failure"), "same-name partial failure remains visible")
expect(collisionWindow.receivePromises([ShelfTestMultiPromise()]), "multi-file receiver begins")
for _ in 0..<100 where shelves.store!.shelf(collisionWindow.shelfID)!.items.count < 5 { drain(0.05) }
expect(Array(shelves.store!.shelf(collisionWindow.shelfID)!.items.suffix(2)).map(\.title) == ["ordered-one.txt", "ordered-two.txt"], "out-of-order callbacks within a receiver retain declared order")
let cancelledProviders = [ShelfTestPromise("cancel.pdf", delay: 0.05), ShelfTestPromise("cancel.pdf", delay: 0.4), ShelfTestPromise("cancel.pdf")]
expect(collisionWindow.receivePromises(cancelledProviders), "multi-receiver cancellation begins")
expect(cancelledProviders.allSatisfy { $0.destination != nil }, "cancelable receivers are all registered within acceptance")
for _ in 0..<100 where (try? FileManager.default.contentsOfDirectory(atPath: incoming.path).contains { $0.hasSuffix("-staged") }) != true { drain(0.01) }
expect((try? FileManager.default.contentsOfDirectory(atPath: incoming.path).contains { $0.hasSuffix("-staged") }) == true, "cancellation occurs after an earlier receiver has staged its result")
collisionWindow.cancelImports(); drain(0.8)
expect(shelves.store!.shelf(collisionWindow.shelfID)!.items.count == 5, "cancelled staged results never enter the shelf")
expect(cancelledProviders[2].destination != nil, "cancellation revokes commits without assuming native writes can be stopped")
expect((try? FileManager.default.contentsOfDirectory(atPath: incoming.path).isEmpty) == true, "collision success failure and cancellation clean receiving and staging directories")
collisionWindow.close()
let droppingWindow = shelves.createForDrag()!
let dropSurface = droppingWindow.dropOverlay
expect(droppingWindow.showsDragEntry && !dropSurface.showsEntryHighlight, "automatic shelf starts in the neutral entry state")
let entryViews = descendantViews(droppingWindow.contentView!)
expect(entryViews.compactMap { $0 as? NSTextField }.contains { $0.stringValue == "放置你的内容项" && !$0.isHiddenOrHasHiddenAncestor }, "entry shows the centered drop prompt")
expect(entryViews.compactMap { $0 as? NSButton }.allSatisfy { $0.isHiddenOrHasHiddenAncestor }, "entry hides all normal shelf buttons")

board.clearContents(); board.writeObjects([source as NSURL])
let dropInfo = ShelfTestDragInfo(window: droppingWindow, board: board)
let detachedFrame = NSRect(x: -90, y: -70, width: 84, height: 64)
dropInfo.testDraggingItems = (0..<3).map { index in
    let item = NSDraggingItem(pasteboardWriter: "fixture-\(index)" as NSString)
    item.setDraggingFrame(detachedFrame, contents: nil)
    return item
}
expect(dropSurface.registeredDraggedTypes.contains(.fileURL), "whole card surface registers file drops")
expect(dropSurface.draggingEntered(dropInfo) == .copy && droppingWindow.receivingDrag, "native destination entry marks a pending drop")
expect(dropSurface.showsEntryHighlight, "drag hover shows the blue outline with the mouse still down")
dropSurface.draggingExited(dropInfo)
expect(!dropSurface.showsEntryHighlight && droppingWindow.showsDragEntry, "dragging away clears the blue outline without activating the normal shelf")
_ = dropSurface.draggingEntered(dropInfo)
shelves.finishDragActivation()
expect(droppingWindow.isVisible, "mouse release cleanup cannot close a pending destination before perform")
expect(dropSurface.prepareForDragOperation(dropInfo) && dropSurface.performDragOperation(dropInfo), "card-wide destination delivers the dropped file")
if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
    expect(dropInfo.animatesToDestination && dropSurface.waitsForNativeLanding && droppingWindow.showsDragEntry,
           "entry waits for AppKit landing before showing normal shelf chrome")
    let frames = dropInfo.testDraggingItems.map(\.draggingFrame)
    expect(frames.allSatisfy { dropSurface.bounds.contains($0) && $0.width <= 52 } && Set(frames.map(\.midX)).count == 3,
           "AppKit gets distinct landing frames for all three drag images")
}
dropSurface.concludeDragOperation(dropInfo); dropSurface.draggingEnded(dropInfo)
shelves.finishDragActivation()
expect(droppingWindow.isVisible && shelves.store!.shelf(droppingWindow.shelfID)!.items.count == 1, "completed file drop keeps the populated automatic shelf")
expect(!droppingWindow.receivingDrag, "completed drop clears pending destination state")
expect(!droppingWindow.showsDragEntry && !dropSurface.showsEntryHighlight, "successful drop begins the transition to normal shelf chrome")
drain(0.42)
expect(droppingWindow.isVisible && droppingWindow.alphaValue == 1 && !droppingWindow.ignoresMouseEvents,
       "window fade-in and post-drop chrome transition leave the shelf visible and interactive")
expect(entryViews.compactMap { $0 as? NSTextField }.filter { $0.stringValue == "放置你的内容项" }.allSatisfy(\.isHidden), "transition retires the entry prompt")
expect(dropSurface.performDragOperation(dropInfo) && shelves.store!.shelf(droppingWindow.shelfID)!.items.count == 1, "repeated perform callback does not duplicate the file")
droppingWindow.contentView!.layoutSubtreeIfNeeded()
expect(dropSurface.frame.size == droppingWindow.contentView!.bounds.size, "drop surface fills the entire square card")
for x in [0.15, 0.5, 0.85] {
    for y in [0.1, 0.5, 0.9] {
        dropInfo.draggingLocation = NSPoint(x: droppingWindow.frame.width * x, y: droppingWindow.frame.height * y)
        dropInfo.draggingSequenceNumber += 1
        let content = droppingWindow.contentView!
        let hit = content.hitTest(content.superview?.convert(dropInfo.draggingLocation, from: nil) ?? dropInfo.draggingLocation)
        expect(hit === dropSurface, "actual view hit testing selects the same top capture layer across the entire card")
        expect(droppingWindow.draggingEntered(dropInfo) == .copy && droppingWindow.prepareForDragOperation(dropInfo), "window fallback accepts top middle and bottom card regions")
        expect(droppingWindow.performDragOperation(dropInfo), "window fallback receives across the card including footer controls")
        droppingWindow.concludeDragOperation(dropInfo); droppingWindow.draggingEnded(dropInfo)
    }
}
let footerButton = descendantViews(droppingWindow.contentView!).compactMap { $0 as? NSButton }.first { $0.title == source.lastPathComponent }!
let footerPoint = footerButton.convert(NSPoint(x: footerButton.bounds.midX, y: footerButton.bounds.midY), to: nil)
expect(droppingWindow.dropOverlay.forwardedView(at: footerPoint) === footerButton, "full capture layer forwards ordinary footer clicks to the real button")
dropInfo.draggingLocation = NSPoint(x: -5, y: -5)
expect(droppingWindow.draggingEntered(dropInfo).isEmpty, "window fallback rejects locations outside the card")
let abandonedWindow = shelves.createForDrag()!
let abandonedSurface = abandonedWindow.dropOverlay
let abandonedInfo = ShelfTestDragInfo(window: abandonedWindow, board: board)
_ = abandonedSurface.draggingEntered(abandonedInfo)
abandonedSurface.draggingExited(abandonedInfo); abandonedSurface.draggingEnded(abandonedInfo)
shelves.finishDragActivation()
RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.25))
expect(!abandonedWindow.isVisible && droppingWindow.isVisible, "cancelled empty drop closes only the empty shelf")
droppingWindow.close()
final class ShelfSamplePaper: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill(); bounds.fill()
        ("KEYLANE\n\nSynthetic document preview\n\n1. Native file icon\n2. Original page proportions\n3. Independent local fixture" as NSString).draw(in: bounds.insetBy(dx: 45, dy: 60), withAttributes: [.font: NSFont.systemFont(ofSize: 24), .foregroundColor: NSColor.black])
    }
}
let paperView = ShelfSamplePaper(frame: NSRect(x: 0, y: 0, width: 595, height: 842))
let paperURLs = (1...2).map { fixtures.appendingPathComponent("preview-paper-\($0).pdf") }
for url in paperURLs { try paperView.dataWithPDF(inside: paperView.bounds).write(to: url) }
let previewFolder = fixtures.appendingPathComponent("Preview Folder", isDirectory: true)
try FileManager.default.createDirectory(at: previewFolder, withIntermediateDirectories: true)
let visualWindow = shelves.create()!
for urls in [[paperURLs[0]], paperURLs, [previewFolder] + paperURLs] {
    try shelves.store!.remove(visualWindow.shelfID)
    for url in urls { try shelves.store!.addFile(url, to: visualWindow.shelfID) }
    visualWindow.refresh(); drain(0.8)
    visualWindow.contentView!.layoutSubtreeIfNeeded()
    let visualPreview = descendantViews(visualWindow.contentView!).compactMap { $0 as? DropShelfPreview }.first!
    let layers = visualPreview.subviews.compactMap { $0 as? NSImageView }.filter { !$0.isHidden && $0.image != nil }
    expect(layers.count == urls.count, "one two and three items render distinct native preview layers")
    expect(visualWindow.frame.width == visualWindow.frame.height, "native stacked preview preserves square shelf geometry")
    let bitmap = visualPreview.bitmapImageRepForCachingDisplay(in: visualPreview.bounds)!
    visualPreview.cacheDisplay(in: visualPreview.bounds, to: bitmap)
    let rendered = NSImage(size: visualPreview.bounds.size)
    rendered.lockFocus()
    NSColor(calibratedWhite: 0.13, alpha: 1).setFill(); NSRect(origin: .zero, size: rendered.size).fill()
    bitmap.draw(in: NSRect(origin: .zero, size: rendered.size))
    rendered.unlockFocus()
    try NSBitmapImageRep(data: rendered.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: root.appendingPathComponent("native-preview-\(urls.count).png"))
}
visualWindow.close()
print("PASS production shelf integration (synthetic pasteboard, not physical drag acceptance)")
}
print("FIXTURE_ROOT " + root.path)
if CommandLine.arguments.contains("--folder-preview") {
    try shelves.store!.remove(window.shelfID)
    for name in ["Dev", "Downloads", "Library"] {
        let folder = fixtures.appendingPathComponent("FolderSamples/" + name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try shelves.store!.addFile(folder, to: window.shelfID)
    }
    window.refresh()
}
if CommandLine.arguments.contains("--manager-preview") {
    precondition(URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath() == root.appendingPathComponent("home").resolvingSymlinksInPath(), "manager fixture requires its isolated home")
    let previewDelegate = Delegate()
    let previewModel = previewDelegate.model
    guard let folderPage = previewModel.launcherModules?.settingsCatalog.page(DropShelfModule.folderObservationID) else {
        fatalError("folder observation settings missing")
    }
    expect(folderPage.parentID == "keylane.drop-shelf", "folder observation uses the shelf settings subpage")
    expect(Set(folderPage.items.map(\.id)) == Set([DropShelfModule.screenshotFolder.id, DropShelfModule.downloadFolder.id]),
           "both folder locations are individually searchable from settings")
    NSApp.delegate = previewDelegate
    previewModel.dropShelf.start(registry: previewModel.menuBar)
    guard let managerStore = previewModel.dropShelf.store else { fatalError(previewModel.dropShelf.error) }
    for old in managerStore.shelves { try managerStore.deleteShelf(old.id) }
    let designShelf = try managerStore.create()
    try managerStore.rename(designShelf, title: "设计素材")
    try managerStore.addFile(imageURL, to: designShelf)
    try managerStore.pin(designShelf, value: true)
    let documentShelf = try managerStore.create()
    try managerStore.rename(documentShelf, title: "本周资料")
    try managerStore.addText("页面草稿与待整理的资料", to: documentShelf)
    try managerStore.addText("https://example.invalid/reference", link: true, to: documentShelf)
    let sampleFolders = try (1...3).map { index in
        let folder = fixtures.appendingPathComponent("manager-folder-\(index)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
    var folderShelfIDs: [UUID] = []
    for _ in 0..<6 {
        let folderShelf = try managerStore.create()
        folderShelfIDs.append(folderShelf)
        for url in sampleFolders { try managerStore.addFile(url, to: folderShelf) }
    }
    previewModel.runCommand(.init(rawValue: "drop-shelf-history"), origin: .search)
    expect(previewModel.pageID == PageID(rawValue: "DropShelfHistory"), "registered manager command opens Launcher page")
    guard let managerPage = previewModel.activeLauncherPage else { fatalError("manager page registration missing") }
    do {
        let controller = previewModel.dropShelf
        let matches = Array(folderShelfIDs.prefix(3))
        for id in matches { try managerStore.rename(id, title: "Keyboard fixture match") }
        controller.managementGridColumns = 4
        controller.searchShelves("Keyboard fixture match")
        let filtered = controller.managedShelves.map(\.id)
        expect(filtered.count == 3 && managerPage.navigateWhileTyping, "search field enables Option-arrow navigation for a single filtered row")
        controller.selectedShelfID = filtered[0]
        managerPage.moveHorizontal?(1)
        expect(controller.selectedShelfID == filtered[1], "horizontal movement reaches the neighboring filtered card")
        controller.searchShelves("")
    }
    let previewWindow = LauncherPanel(contentRect: NSRect(x: 100, y: 100, width: 760, height: 470), styleMask: [.borderless], backing: .buffered, defer: false)
    previewDelegate.window = previewWindow
    previewWindow.title = "Keylane Shelf Manager — Isolated Preview"
    previewWindow.isOpaque = false; previewWindow.backgroundColor = .clear
    let hosted = NSHostingView(rootView: Launcher(model: previewModel))
    hosted.sizingOptions = []
    previewWindow.contentView = LauncherGlassHostView(content: hosted)
    previewWindow.orderFrontRegardless()
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    NotificationCenter.default.post(name: .launcherShown, object: nil)
    for mode in ["dark", "light"] {
        previewModel.appearance = mode
        previewWindow.appearance = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        hosted.layoutSubtreeIfNeeded()
        let previews = descendantViews(hosted).compactMap { $0 as? DropShelfPreview }
            .filter { $0.imageView.image != nil && !$0.isHiddenOrHasHiddenAncestor }
        let gridColumns = previewModel.dropShelf.managementGridColumns
        let spacing: CGFloat = 12
        let inset = VisualStyle.launcherEdgeInset
        let cellWidth = (hosted.bounds.width - 2 * inset - CGFloat(gridColumns - 1) * spacing) / CGFloat(gridColumns)
        let centers = (0..<gridColumns).map { inset + cellWidth / 2 + CGFloat($0) * (cellWidth + spacing) }
        var stackedCount = 0
        for preview in previews {
            let imageViews: [NSImageView] = preview.subviews.compactMap { $0 as? NSImageView }
            let visibleImages = imageViews.filter { view in view.image != nil && !view.isHidden }
            if visibleImages.count == 3 { stackedCount += 1 }
        }
        expect(gridColumns == 4 && stackedCount > 0, "manager loads three-image stacks in the four-column grid")
        expect(previews.allSatisfy { preview in
            let frame = preview.convert(preview.bounds, to: hosted)
            return abs(frame.width - (cellWidth - 20)) < 2 && centers.contains { abs($0 - frame.midX) < 2 }
        }, "single and stacked thumbnails stay centered within their own card")
        guard let bitmap = hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds) else { fatalError("manager snapshot allocation") }
        hosted.cacheDisplay(in: hosted.bounds, to: bitmap)
        var visibleSamples = 0
        for x in stride(from: 0, to: bitmap.pixelsWide, by: max(1, bitmap.pixelsWide / 25)) {
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: max(1, bitmap.pixelsHigh / 25)) {
                if (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.1 { visibleSamples += 1 }
            }
        }
        expect(visibleSamples > 5, "Launcher manager snapshot contains visible content")
        try bitmap.representation(using: .png, properties: [:])!.write(to: root.appendingPathComponent("manager-" + mode + ".png"))

    }
    withExtendedLifetime(previewDelegate) { print("PASS registered Launcher manager mounted in light and dark appearance (visual QA separate)") }
    if !CommandLine.arguments.contains("--manager-interactive"), let id = folderShelfIDs.first {
        previewWindow.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        expect(previewWindow.isVisible && previewWindow.isKeyWindow, "Launcher is visible and key before pinning")
        let launcherOpeningOrder = previewModel.dropShelf.managedShelves.map(\.id)
        previewModel.dropShelf.toggleManagedPin(id)
        expect(previewModel.dropShelf.managedShelves.map(\.id) == launcherOpeningOrder,
               "registered Launcher lifecycle freezes grid order while its pin is pressed")
        let pinnedWindow = NSApp.windows.compactMap { $0 as? DropShelfWindow }.first { $0.shelfID == id }
        guard let pinnedWindow else { fatalError("pinned shelf did not open") }
        expect(previewWindow.isVisible && previewWindow.isKeyWindow && pinnedWindow.isVisible,
               "pinning presents a desktop shelf and preserves Launcher keyboard focus")
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            RunLoop.main.run(until: Date().addingTimeInterval(0.12))
            expect(pinnedWindow.alphaValue > 0 && pinnedWindow.alphaValue < 1,
                   "pinning fades the desktop shelf through an intermediate opacity")
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        expect(pinnedWindow.alphaValue == 1 && previewWindow.isKeyWindow, "pinned shelf finishes fading while Launcher stays key")
        let contentFrame = pinnedWindow.contentView?.frame.size
        expect(pinnedWindow.frame.size == DropShelfWindow.compactSize && contentFrame == pinnedWindow.frame.size,
               "pinning a saved three-folder shelf opens a square desktop window and glass: \(pinnedWindow.frame), \(String(describing: contentFrame))")
        pinnedWindow.toggleDetails(); RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        expect(pinnedWindow.frame.width > pinnedWindow.frame.height, "pinned desktop shelf can still expand")
        pinnedWindow.toggleDetails(); RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        expect(pinnedWindow.frame.size == DropShelfWindow.compactSize, "pinned desktop shelf collapses to a square")
        pinnedWindow.close()
    }
    if CommandLine.arguments.contains("--manager-interactive") {
        previewModel.appearance = "dark"
        previewWindow.appearance = NSAppearance(named: .darkAqua)
        previewWindow.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        NSApp.run()
    }
    previewWindow.close(); previewModel.dropShelf.stop(); previewModel.menuBar.shutdown(); NSApp.delegate = nil
}
// Exercise the actual handoff into an AppKit shelf from production folder watchers.
func verifyWatcherHandoff() throws {
    let watch = fixtures.appendingPathComponent("WatchLatency", isDirectory: true)
    let shots = watch.appendingPathComponent("Shots", isDirectory: true)
    let downloads = watch.appendingPathComponent("Downloads", isDirectory: true)
    let oldShot = shots.appendingPathComponent("Screenshot baseline.png")
    let oldDownload = downloads.appendingPathComponent("baseline.txt")
    let screenshot = shots.appendingPathComponent("Screenshot latency.png")
    let temporary = downloads.appendingPathComponent("latency.zip.crdownload")
    let completed = downloads.appendingPathComponent("latency.zip")
    for folder in [shots, downloads] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    let bytes = try Data(contentsOf: imageURL)
    try bytes.write(to: oldShot)
    try Data([0]).write(to: oldDownload)
    let suite = "org.keylane.test.shelf-latency." + UUID().uuidString
    let configuration = UserDefaults(suiteName: suite)!
    defer { configuration.removePersistentDomain(forName: suite) }
    try configuration.set(JSONEncoder().encode([ScreenshotScope(path: shots.path, bookmark: nil)]), forKey: "screenshotScopes")
    try configuration.set(JSONEncoder().encode(ScreenshotScope(path: downloads.path, bookmark: nil)), forKey: "downloads.folder")
    let library = ScreenshotLibrary(defaults: configuration)
    let downloader = DownloadsController(defaults: configuration)
    defer { library.enabled = false; downloader.setEnabled(false) }
    var handoff: [String: TimeInterval] = [:]
    func add(_ urls: [URL], source: DropShelfController.AutomaticSource) -> Bool {
        for url in urls { handoff[url.lastPathComponent] = ProcessInfo.processInfo.systemUptime }
        return shelves.addAutomaticFiles(urls, source: source)
    }
    library.addToShelf = { add($0, source: .screenshot) }
    downloader.addAutomaticallyToShelf = { add($0, source: .download) }
    library.autoShelf = true; library.enabled = true; library.start()
    downloader.autoShelf = true; downloader.setEnabled(true)
    func waitFor(_ condition: () -> Bool) {
        let deadline = ProcessInfo.processInfo.systemUptime + 8
        while !condition(), ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }
    waitFor { library.results.count == 1 && downloader.files.count == 1 }
    expect(library.results.count == 1 && downloader.files.count == 1 && handoff.isEmpty, "watch latency fixture seeds baseline without opening shelves")
    library.stop()

    func measure(_ url: URL, action: () throws -> Void) throws {
        let began = ProcessInfo.processInfo.systemUptime
        try action()
        func visibleShelf() -> DropShelfWindow? {
            NSApp.windows.compactMap { $0 as? DropShelfWindow }.first { panel in
                panel.controller === shelves && panel.isVisible && panel.alphaValue > 0.5
                    && shelves.store?.shelf(panel.shelfID)?.items.contains { $0.title == url.lastPathComponent } == true
            }
        }
        waitFor { visibleShelf() != nil }
        guard let panel = visibleShelf(), let delivered = handoff[url.lastPathComponent] else {
            expect(false, "watcher opens a populated, visible shelf")
            return
        }
        let visible = ProcessInfo.processInfo.systemUptime
        print(String(format: "MEASURE watcher %@: handoff %.3f s, populated window %.3f s, window stage %.3f s",
                     url.lastPathComponent, delivered - began, visible - began, visible - delivered))
        shelves.removeManagedShelf(panel.shelfID)
    }
    try measure(screenshot) { try bytes.write(to: screenshot, options: .atomic) }
    try Data([1]).write(to: temporary)
    try measure(completed) { try FileManager.default.moveItem(at: temporary, to: completed) }
}
try verifyWatcherHandoff()
if CommandLine.arguments.contains("--image-preview") {
    try shelves.store!.remove(window.shelfID)
    try shelves.store!.addFile(imageURL, to: window.shelfID)
    window.refresh()
}
if CommandLine.arguments.contains("--region-interactive") {
    if let screen = NSScreen.main {
        window.setFrameOrigin(NSPoint(x: 550, y: screen.frame.maxY - 660))
    }
    let receive = window.dropOverlay.receive
    var nativeCount = 0
    window.dropOverlay.receive = { board in
        let result = receive?(board) ?? false
        nativeCount += 1
        print("NATIVE_DROP count=\(nativeCount) accepted=\(result) point=\(NSEvent.mouseLocation)")
        return result
    }
    print("NATIVE_TARGET frame=\(window.frame)")
}
if CommandLine.arguments.contains("--interactive") {
    NSApp.run()
} else {
    window.close(); shelves.stop(); registry.shutdown()
}

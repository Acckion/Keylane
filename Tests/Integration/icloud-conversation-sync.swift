import Foundation
import AppKit
import KeylaneCore
@testable import Keylane

private final class FixtureFlag: @unchecked Sendable {
    // Only accessed by the main-loop fixture and repository completions on that loop.
    var value = false
}
private struct SyncFixtureFailure: Error { let line: UInt }
private func check(_ value: @autoclosure () throws -> Bool, line: UInt = #line) throws {
    if try !value() { throw SyncFixtureFailure(line: line) }
}
private func deferred(_ operation: () throws -> Void, line: UInt = #line) throws {
    do { try operation(); throw SyncFixtureFailure(line: line) } catch SyncError.deferred { }
}
private func spin(until predicate: () -> Bool, line: UInt = #line) throws {
    let deadline = Date().addingTimeInterval(4)
    while !predicate(), Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    try check(predicate(), line: line)
}
private func drain(_ repository: AIConversationRepository) throws {
    let finished = FixtureFlag()
    repository.perform({ _ in true }) { _ in finished.value = true }
    try spin { finished.value }
}

/// Production repository, session and transport; never Model, NSApplication or a provider request.
func verifyConversationSync(defaults: UserDefaults) throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent("keylane-conversation-sync-" + UUID().uuidString)
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: root) }
    let aURL = root.appendingPathComponent("A/AI/history.sqlite")
    let bURL = root.appendingPathComponent("B/AI/history.sqlite")
    let a = AIConversationRepository(url: aURL), b = AIConversationRepository(url: bURL)
    let controller = CloudSyncController(model: nil, defaults: defaults)
    try check(!controller.enabled && !controller.categories.contains(.clipboard))
    let connection = AIConnection(name: "Synthetic", endpoint: "https://synthetic-private-endpoint.invalid/token", model: "fixture", mode: .complete)
    var project = AIChatProject()
    project.name = "Synthetic project"; project.instructions = "Synthetic instructions"
    project.directory = root.appendingPathComponent("local-only-directory")
    project.directoryBookmark = Data("synthetic-bookmark-never-export".utf8)
    try a.saveProject(project)
    var attachment = AIConversationAttachment(title: "Synthetic private attachment", text: "synthetic-attachment-body-never-export")
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 4, bitsPerPixel: 32)!
    let image = try AIImageInput(data: bitmap.representation(using: .png, properties: [:])!, mediaType: "image/png", width: 1, height: 1)
    attachment.image = image
    attachment.visualSource = .init(application: "Synthetic private app", windowTitle: "Synthetic private window", windowID: 1, capturedAt: Date(), usedAccessibility: true)
    var turn = AIConversationTurn(question: "Synthetic question", attachments: [attachment])
    turn.answer = "Synthetic answer"; turn.complete = true
    let id = UUID()
    let record = AIChatRecord(id: id, content: .init(model: .init(connection), turns: [turn], instructions: "Synthetic chat instructions"))
    try a.save(record, title: "Synthetic title", projectID: project.id)
    let payloads = try a.snapshot().values
    let chatData = payloads[id.uuidString]!, projectData = payloads["project:" + project.id.uuidString]!
    let wire = String(decoding: chatData + projectData, as: UTF8.self)
    for prohibited in ["attachments", "files", "image", "visualSource", "resourceSnapshot", "directory", "directoryBookmark", "synthetic-private-endpoint", "synthetic-attachment-body", "synthetic-bookmark", connection.id.uuidString] {
        try check(!wire.contains(prohibited))
    }
    try check(!wire.contains(image.data.base64EncodedString()))
    // Arrival before its project is durable/deferred, never silently ungrouped.
    try deferred { try b.apply(id: id.uuidString, data: chatData) }
    try b.apply(id: "project:" + project.id.uuidString, data: projectData)
    try b.apply(id: id.uuidString, data: chatData)
    try check(try b.list().first?.projectID == project.id)
    try check(try b.projects().first?.directory == nil && b.projects().first?.directoryBookmark == nil)
    try check(try b.load(id)?.content.turns.first?.attachments == nil)
    try check(try b.load(id)?.content.model.endpoint == "keylane-sync:unavailable")
    try check(try b.current(id: id.uuidString) == chatData)
    // Legacy wire omits projectID and every attachment; preserve both local-only fields.
    var legacy = try JSONSerialization.jsonObject(with: chatData) as! [String: Any]
    legacy["syncVersion"] = nil; legacy["projectID"] = nil; legacy["title"] = "Legacy title"
    let legacyData = try JSONSerialization.data(withJSONObject: legacy)
    try a.apply(id: id.uuidString, data: legacyData)
    try check(try a.list().first?.projectID == project.id)
    try check(try a.load(id)?.content.turns.first?.attachments == [attachment])
    try check(try a.load(id)?.content.model == .init(connection))
    // A changed question/removal cannot rebind or discard a local attachment.
    var destructive = legacy
    var content = destructive["content"] as! [String: Any]
    content["turns"] = []; destructive["content"] = content
    try deferred { try a.apply(id: id.uuidString, data: JSONSerialization.data(withJSONObject: destructive)) }
    try check(try a.load(id)?.content.turns.first?.attachments == [attachment])
    var future = legacy; future["syncVersion"] = 3
    do { try a.apply(id: id.uuidString, data: JSONSerialization.data(withJSONObject: future)); throw SyncFixtureFailure(line: #line) }
    catch SyncError.newerVersion { }
    // Project changes preserve the target Mac's directory grant.
    var projectJSON = try JSONSerialization.jsonObject(with: projectData) as! [String: Any]
    projectJSON["name"] = "Remote project name"
    try a.apply(id: "project:" + project.id.uuidString, data: JSONSerialization.data(withJSONObject: projectJSON))
    try check(try a.projects().first?.directoryBookmark == project.directoryBookmark)
    // Use the same open-history entry point as Quick AI and independent Chat.
    for observe in [true, false] {
        let configuration = AIConfiguration(preferences: defaults)
        var session: AIConversationSession? = AIConversationSession(configuration: configuration, runtime: AIRuntime(), history: a,
                                                                   observesDefaultConnection: observe, readKey: { _ in throw SyncFixtureFailure(line: #line) })
        session!.openChat(id)
        try spin { session?.chatID == id && session?.loadingChat == false }
        session!.composer.text = "Synthetic unsent draft"
        session!.composer.attachments = [attachment]
        let draftID = session!.composer.draftID
        let before = session!.turns
        // A separately constructed sync repository must see the active reservation too.
        let importer = AIConversationRepository(url: aURL)
        // Another imported chat refreshes the sidebar without reloading this active draft.
        let otherID = UUID()
        var other = legacy; other["id"] = otherID.uuidString
        try importer.apply(id: otherID.uuidString, data: JSONSerialization.data(withJSONObject: other))
        try spin { session!.chats.contains { $0.id == otherID } }
        try deferred { try importer.apply(id: id.uuidString, data: chatData) }
        try deferred { try importer.apply(id: "project:" + project.id.uuidString, data: nil) }
        try deferred { try importer.apply(id: id.uuidString, data: nil) }
        try check(session!.turns == before && session!.composer.text == "Synthetic unsent draft")
        try check(session!.composer.draftID == draftID && session!.composer.attachments == [attachment])
        weak let released = session
        session = nil
        try spin { released == nil }
        try drain(a)
        try importer.apply(id: id.uuidString, data: legacyData)
    }
    // A queued load/save remains protected through its main-loop completion.
    let started = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
    let completed = FixtureFlag()
    a.perform({ _ in started.signal(); resume.wait(); return true }) { _ in completed.value = true }
    try check(started.wait(timeout: .now() + 2) == .success)
    try deferred { try bReservationImport(aURL, id: id, data: legacyData) }
    resume.signal()
    try spin { completed.value }
    try bReservationImport(aURL, id: id, data: legacyData)
    // Deletion preserves the entire local record (including image) outside the sync folder.
    try a.apply(id: id.uuidString, data: nil)
    try check(try a.load(id) == nil)
    let recovery = aURL.deletingLastPathComponent().appendingPathComponent("SyncRecovery")
    let backups = try files.contentsOfDirectory(at: recovery, includingPropertiesForKeys: nil)
    try check(try backups.contains { String(decoding: try Data(contentsOf: $0), as: UTF8.self).contains("synthetic-attachment-body-never-export") })
    for file in backups {
        let mode = try files.attributesOfItem(atPath: file.path)[.posixPermissions] as! NSNumber
        try check(mode.intValue == 0o600)
    }
    // Actual two-library transport: project-first dependency recovers on the next pass.
    try a.save(record, title: "Synthetic title", projectID: project.id)
    let transport = try SyncDriveTransport(directory: root.appendingPathComponent("SyntheticDrive"))
    let la = root.appendingPathComponent("A/Sync"), lb = root.appendingPathComponent("B/Sync")
    let contribution = LauncherSyncContribution(category: .chats, make: { AIConversationRepository(url: $0.appendingPathComponent("AI/history.sqlite")) })
    let deviceA = UUID(), deviceB = UUID()
    _ = try CloudSyncController.synchronize(local: la, journalID: "synthetic", deviceID: deviceA, transport: transport,
                                          contributions: [contribution], categories: [.chats], name: "Synthetic A")
    do {
        _ = try CloudSyncController.synchronize(local: lb, journalID: "synthetic", deviceID: deviceB, transport: transport,
                                              contributions: [contribution], categories: [.chats], name: "Synthetic B")
    } catch SyncError.deferred { }
    _ = try CloudSyncController.synchronize(local: lb, journalID: "synthetic", deviceID: deviceB, transport: transport,
                                          contributions: [contribution], categories: [.chats], name: "Synthetic B")
    try check(try b.list().first?.projectID == project.id)
    try check(try b.load(id)?.content.turns.first?.attachments == nil)
    var active: AIConversationSession? = AIConversationSession(configuration: AIConfiguration(preferences: defaults), runtime: AIRuntime(), history: b,
                                                               observesDefaultConnection: false, readKey: { _ in throw SyncFixtureFailure(line: #line) })
    active!.openChat(id)
    try spin { active?.chatID == id && active?.loadingChat == false }
    active!.composer.text = "Draft survives restarted sync"
    active!.composer.attachments = [attachment]
    let activeDraft = active!.composer.draftID
    try a.update(id, change: .rename("Remote title after initial synchronization"))
    _ = try CloudSyncController.synchronize(local: la, journalID: "synthetic", deviceID: deviceA, transport: transport,
                                          contributions: [contribution], categories: [.chats], name: "Synthetic A")
    for _ in 0..<2 {
        try deferred {
            _ = try CloudSyncController.synchronize(local: lb, journalID: "synthetic", deviceID: deviceB, transport: transport,
                                                  contributions: [contribution], categories: [.chats], name: "Synthetic B")
        }
        try check(active!.composer.text == "Draft survives restarted sync" && active!.composer.draftID == activeDraft)
        try check(active!.composer.attachments == [attachment])
        try check(try files.contentsOfDirectory(atPath: lb.appendingPathComponent("synthetic/Intents").path).count == 1)
    }
    active = nil
    try drain(b)
    _ = try CloudSyncController.synchronize(local: lb, journalID: "synthetic", deviceID: deviceB, transport: transport,
                                          contributions: [contribution], categories: [.chats], name: "Synthetic B")
    try check(try b.summary(id)?.title == "Remote title after initial synchronization")
    try check(try files.contentsOfDirectory(atPath: lb.appendingPathComponent("synthetic/Intents").path).isEmpty)
    let enumerator = files.enumerator(at: root.appendingPathComponent("SyntheticDrive"), includingPropertiesForKeys: [.isRegularFileKey])!
    for case let file as URL in enumerator where (try file.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
        let bytes = try Data(contentsOf: file)
        let text = String(decoding: bytes, as: UTF8.self)
        try check(!text.contains("synthetic-attachment-body") && !text.contains("synthetic-bookmark") && !text.contains("synthetic-private-endpoint"))
    }
    print("Conversation sync: portable text/project wire, legacy attachment preservation, active Quick/Chat drafts, queued operations, local recovery and two-library transport passed")
}
private func bReservationImport(_ url: URL, id: UUID, data: Data) throws {
    try AIConversationRepository(url: url).apply(id: id.uuidString, data: data)
}

func verifyReadOnlyChatExit(defaults: UserDefaults) throws {
    let files = FileManager.default
    for switchChat in [false, true] {
        for remoteDelete in [false, true] {
            for localEdit in [false, true] {
                let root = files.temporaryDirectory.appendingPathComponent("keylane-sync-chat-exit-" + UUID().uuidString)
                defer { try? files.removeItem(at: root) }
                let a = AIConversationRepository(url: root.appendingPathComponent("A/history.sqlite"))
                let b = AIConversationRepository(url: root.appendingPathComponent("B/history.sqlite"))
                let transport = try SyncDriveTransport(directory: root.appendingPathComponent("cloud"))
                let la = root.appendingPathComponent("A/Sync"), lb = root.appendingPathComponent("B/Sync")
                func run(_ store: AIConversationRepository, _ local: URL) throws {
                    _ = try SyncEngine.run(local: local, transport: transport, participants: [store], name: "Synthetic")
                }
                let id = UUID(), otherID = UUID()
                var turn = AIConversationTurn(question: "Synthetic exit question")
                turn.answer = "Base answer"; turn.complete = true; turn.progress = .init()
                let content = AIChatRecord.Content(model: .init(syncedModel: "fixture"), turns: [turn])
                try a.save(.init(id: id, content: content), title: "Synthetic", projectID: nil)
                try a.save(.init(id: otherID, content: content), title: "Other", projectID: nil)
                try run(a, la); try run(b, lb)
                let session = AIConversationSession(configuration: AIConfiguration(preferences: defaults), runtime: AIRuntime(), history: a,
                                                    observesDefaultConnection: false, readKey: { _ in throw SyncFixtureFailure(line: #line) })
                session.beginChat()
                session.openChat(id)
                try spin { session.chatID == id && !session.loadingChat }
                let original = try a.current(id: id.uuidString)
                if remoteDelete { try b.remove(id) }
                else {
                    var next = turn; next.answer = "Remote answer"
                    var addition = AIConversationTurn(question: "Remote new question"); addition.answer = "Remote new answer"; addition.complete = true
                    try b.save(.init(id: id, content: .init(model: content.model, turns: [next, addition])), title: "Synthetic", projectID: nil)
                }
                try run(b, lb)
                try deferred { try run(a, la) }
                if localEdit { session.chatInstructions = "Genuine local edit" }
                if switchChat {
                    session.openChat(otherID)
                    try spin { session.chatID == otherID && !session.loadingChat }
                } else { session.closeChat() }
                try drain(a)
                if !localEdit { try check(try a.current(id: id.uuidString) == original) }
                try run(a, la); try run(b, lb)
                if localEdit {
                    try check(try a.load(id)?.content.instructions == "Genuine local edit")
                    try check(try a.load(id)?.content.turns.first?.answer == "Base answer")
                    try check(try b.load(id)?.content.instructions == "Genuine local edit")
                } else if remoteDelete {
                    try check(try a.load(id) == nil && b.load(id) == nil)
                } else {
                    try check(try a.load(id)?.content.turns.count == 2)
                    try check(try a.load(id)?.content.turns.first?.answer == "Remote answer")
                }
                try check(try files.contentsOfDirectory(atPath: la.appendingPathComponent("Intents").path).isEmpty)
                session.closeChat(); try drain(a)
            }
        }
    }
    print("Actual closeChat/openChat matrix passed: remote update/delete survives read-only exit; genuine local edits remain protected")
}

func verifySyncRecoveryDestinations(defaults: UserDefaults) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("keylane-sync-recovery-route-" + UUID().uuidString)
    let bookmark = Data("synthetic-folder-identifier-only".utf8)
    defaults.set(bookmark, forKey: "sync.folderBookmark")
    defer { defaults.removeObject(forKey: "sync.folderBookmark") }
    let controller = CloudSyncController(model: nil, defaults: defaults, localDirectory: root.appendingPathComponent("Sync"))
    try check(controller.recoveryURL(.syncProjection) == root.appendingPathComponent("Sync/" + SyncHash.digest(bookmark) + "/Recovery", isDirectory: true))
    try check(controller.recoveryURL(.completeConversation) == root.appendingPathComponent("AI/SyncRecovery", isDirectory: true))
    defaults.removeObject(forKey: "sync.folderBookmark")
    try check(controller.recoveryURL(.syncProjection) == nil)
    try check(controller.recoveryURL(.completeConversation) != nil)
    print("Separate projection/full local recovery destinations passed without opening either directory")
}

// Benign plain text only. No keyboard events, target application, accessibility query or paste.
func verifySyncedSnippetApproval(defaults: UserDefaults) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("keylane-sync-snippet-approval-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("data.sqlite")
    let store = try Store(url: url)
    let local = Snippet(title: "Local greeting", text: "Hello from this Mac", keyword: "local-greeting")
    let remote = Snippet(title: "Remote greeting", text: "Hello from another Mac", keyword: "remote-greeting")
    try store.save(local.record())
    let participant = SnippetsSyncParticipant(url: url)
    let first = try remote.record()
    try participant.apply(id: first.id, data: SyncHash.encode(first))
    let controller = SnippetsController(storageURL: url, preferences: defaults)
    controller.start(presentArguments: {})
    defer { controller.stop() }
    try check(!controller.expandsKeywords && !controller.expansionActive)
    try check(controller.entries.contains(remote) && controller.automaticExpansionEntries == [local])
    try check(controller.pendingExpansionApprovalIDs == [remote.id])
    try check(!controller.allowsAutomaticExpansion(remote) && controller.allowsAutomaticExpansion(local))
    controller.approveAutomaticExpansion(remote)
    try check(controller.pendingExpansionApprovalIDs.isEmpty && controller.allowsAutomaticExpansion(remote))
    // A restart retains this Mac's approval; the wire payload contains no approval.
    try check(try !String(decoding: participant.current(id: first.id)!, as: UTF8.self).contains("approved_digest"))
    let restarted = try Store(url: url)
    try check(try restarted.snippetMayExpand(remote))
    try participant.apply(id: first.id, data: SyncHash.encode(first)) // Idempotent replay keeps exact approval.
    controller.reloadFromSync()
    try check(controller.allowsAutomaticExpansion(remote))
    var changed = remote; changed.text = "A revised greeting from another Mac"
    let changedRecord = try changed.record()
    try participant.apply(id: changedRecord.id, data: SyncHash.encode(changedRecord))
    // Runtime guard rejects a stale selected/indexed copy even before UI reload.
    try check(!controller.allowsAutomaticExpansion(remote))
    controller.reloadFromSync()
    try check(controller.entries.contains(changed) && !controller.automaticExpansionEntries.contains(changed))
    try check(!controller.allowsAutomaticExpansion(changed))
    controller.approveAutomaticExpansion(remote) // Stale menu selection cannot approve revised text.
    try check(!controller.allowsAutomaticExpansion(changed))
    controller.approveAutomaticExpansion(changed)
    try check(controller.allowsAutomaticExpansion(changed))
    let receiver = SnippetsSyncParticipant(url: root.appendingPathComponent("other/data.sqlite"))
    try receiver.apply(id: changedRecord.id, data: participant.current(id: changedRecord.id))
    try check(try Store(url: root.appendingPathComponent("other/data.sqlite")).snippetsRequiringExpansionApproval() == [changed.id])
    try check(!controller.expansionActive)
    print("Synced snippet approval passed: pure text/state quarantine, explicit approval, restart, remote revision, stale approval rejection and no trust on wire")
}

func verifyCommandConflictCategoryIsolation() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent("keylane-sync-command-isolation-" + UUID().uuidString)
    let suiteA = "org.keylane.tests.sync-command-a." + UUID().uuidString
    let suiteB = "org.keylane.tests.sync-command-b." + UUID().uuidString
    let aDefaults = UserDefaults(suiteName: suiteA)!, bDefaults = UserDefaults(suiteName: suiteB)!
    defer { try? files.removeItem(at: root); aDefaults.removePersistentDomain(forName: suiteA); bDefaults.removePersistentDomain(forName: suiteB) }
    let key = Shortcut(key: 12, modifiers: 2048)
    aDefaults.set(try SyncHash.encode(["synthetic-remote-command": key]), forKey: "shortcuts")
    bDefaults.set(try SyncHash.encode(["synthetic-local-command": key]), forKey: "shortcuts")
    let aCommands = CommandsSyncParticipant(defaults: aDefaults), bCommands = CommandsSyncParticipant(defaults: bDefaults)
    let aChat = AIConversationRepository(url: root.appendingPathComponent("A/history.sqlite"))
    let bChat = AIConversationRepository(url: root.appendingPathComponent("B/history.sqlite"))
    let aSnippets = SnippetsSyncParticipant(url: root.appendingPathComponent("A/data.sqlite"))
    let bSnippets = SnippetsSyncParticipant(url: root.appendingPathComponent("B/data.sqlite"))
    var turn = AIConversationTurn(question: "Synthetic category question"); turn.answer = "Synthetic category answer"; turn.complete = true
    let id = UUID()
    try aChat.save(.init(id: id, content: .init(model: .init(syncedModel: "fixture"), turns: [turn])))
    let transport = try SyncDriveTransport(directory: root.appendingPathComponent("cloud"))
    let la = root.appendingPathComponent("A/Sync"), lb = root.appendingPathComponent("B/Sync")
    _ = try SyncEngine.run(local: la, transport: transport, participants: [aCommands, aChat, aSnippets], name: "A")
    let snippet = Snippet(title: "Synthetic local note", text: "Ordinary local text")
    try Store(url: root.appendingPathComponent("B/data.sqlite")).save(snippet.record())
    for _ in 0..<2 {
        do {
            _ = try SyncEngine.run(local: lb, transport: transport, participants: [bCommands, bChat, bSnippets], name: "B")
            throw SyncFixtureFailure(line: #line)
        } catch let failure as SyncCategoryFailures {
            try check(failure.categories == [.commands])
            try check(failure.localizedDescription.contains("快捷键冲突") || failure.localizedDescription.contains("快捷键与本机快捷键冲突"))
        }
        try check(try bChat.load(id)?.content.turns.first?.answer == "Synthetic category answer")
        try check(try transport.manifests().flatMap(\.entries).contains { $0.category == .snippets && $0.id == "snippet:" + snippet.id })
        try check(try files.contentsOfDirectory(atPath: lb.appendingPathComponent("Intents").path).count == 1)
    }
    // Resolving the local preference alone unblocks its original persistent intent.
    bDefaults.set(try SyncHash.encode(["synthetic-local-command": Shortcut(key: 13, modifiers: 2048)]), forKey: "shortcuts")
    _ = try SyncEngine.run(local: lb, transport: transport, participants: [bCommands, bChat, bSnippets], name: "B")
    let bindings = try JSONDecoder().decode([String: Shortcut].self, from: bDefaults.data(forKey: "shortcuts")!)
    try check(bindings["synthetic-remote-command"] == nil && bindings["synthetic-local-command"]?.key == 13)
    let inbox = SyncedShortcutInbox(defaults: bDefaults)
    let candidate = try inbox.pending().first { $0.command == "synthetic-remote-command" }!
    let approved = try inbox.approve(candidate) { proposed in
        try check(proposed["synthetic-remote-command"] == key)
    }
    try check(approved["synthetic-remote-command"] == key)
    try check(try files.contentsOfDirectory(atPath: lb.appendingPathComponent("Intents").path).isEmpty)
    print("Production command adapter conflict/retry isolation passed; chats/snippets proceed; no system hotkeys registered")
}

func verifySyncedShortcutQuarantine(defaults: UserDefaults) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("keylane-sync-shortcut-wire-" + UUID().uuidString)
    let suite = "org.keylane.tests.synced-shortcut-peer." + UUID().uuidString
    let peerDefaults = UserDefaults(suiteName: suite)!
    defer { try? FileManager.default.removeItem(at: root); peerDefaults.removePersistentDomain(forName: suite) }
    let command = "synthetic-state-only-action"
    let old = Shortcut(key: 1, modifiers: 2048), next = Shortcut(key: 2, modifiers: 4096)
    defaults.set(try SyncHash.encode([command: old]), forKey: "shortcuts")
    defer { defaults.removeObject(forKey: "shortcuts"); defaults.removeObject(forKey: SyncedShortcutInbox.storageKey) }
    peerDefaults.set(try SyncHash.encode([command: next]), forKey: "shortcuts")
    let source = CommandsSyncParticipant(defaults: peerDefaults), target = CommandsSyncParticipant(defaults: defaults)
    let local = root.appendingPathComponent("local"), peer = root.appendingPathComponent("peer")
    let transport = try SyncDriveTransport(directory: root.appendingPathComponent("cloud"))
    _ = try SyncEngine.run(local: peer, transport: transport, participants: [source], name: "Synthetic peer")
    _ = try SyncEngine.run(local: local, transport: transport, participants: [target], name: "Synthetic local")
    let inbox = SyncedShortcutInbox(defaults: defaults)
    try check(try inbox.activeBindings()[command] == old && inbox.wireBindings()[command] == next)
    let candidate = try inbox.pending().first { $0.command == command }!
    let controller = CloudSyncController(model: nil, defaults: defaults, localDirectory: root.appendingPathComponent("Sync"))
    controller.refreshShortcutInbox()
    try check(controller.pendingShortcuts.contains(candidate))
    let before = try target.current(id: "shortcut/" + command)
    let originalStamps = try transport.manifests().flatMap(\.entries).filter { $0.id == "shortcut/" + command }.map(\.stamp)
    _ = try inbox.approve(candidate) { proposed in try check(proposed[command] == next) }
    controller.refreshShortcutInbox()
    try check(controller.pendingShortcuts.isEmpty)
    try check(try target.current(id: "shortcut/" + command) == before)
    _ = try SyncEngine.run(local: local, transport: transport, participants: [target], name: "Synthetic local")
    let stamps = try transport.manifests().flatMap(\.entries).filter { $0.id == "shortcut/" + command }.map(\.stamp)
    try check(stamps.sorted() == originalStamps.sorted())
    for payload in try target.snapshot().values.values {
        let text = String(decoding: payload, as: UTF8.self)
        try check(!text.contains(candidate.id.uuidString) && !text.contains("localBinding") && !text.contains("invalidReceipt"))
    }
    // A peer change stays a new local proposal; a deletion invalidates its old UI action.
    peerDefaults.set(try SyncHash.encode([command: old]), forKey: "shortcuts")
    _ = try SyncEngine.run(local: peer, transport: transport, participants: [source], name: "Synthetic peer")
    _ = try SyncEngine.run(local: local, transport: transport, participants: [target], name: "Synthetic local")
    let stale = try inbox.pending().first { $0.command == command }!
    controller.refreshShortcutInbox()
    controller.reviewShortcut(stale)
    try check(controller.shortcutReviewText(stale).contains(command) && controller.shortcutReviewText(stale).contains(old.label))
    peerDefaults.set(try SyncHash.encode([String: Shortcut]()), forKey: "shortcuts")
    _ = try SyncEngine.run(local: peer, transport: transport, participants: [source], name: "Synthetic peer")
    _ = try SyncEngine.run(local: local, transport: transport, participants: [target], name: "Synthetic local")
    controller.refreshShortcutInbox()
    try check(controller.shortcutApproval == stale) // Confirmation data never retargets to a new candidate.
    do { _ = try inbox.approve(controller.shortcutApproval!) { _ in throw SyncFixtureFailure(line: #line) }; throw SyncFixtureFailure(line: #line) }
    catch SyncError.cancelled { }
    try check(try inbox.activeBindings()[command] == next)
    let deletion = try inbox.pending().first { $0.command == command }!
    try check(deletion.shortcut == nil && deletion.id != stale.id)
    print("Production shortcut wire/inbox passed: active binding preserved, precise local approval, no trust upload or approval echo, remote deletion invalidates stale UI action; no registration or execution")
}

// Resolves synthetic command metadata only; never invokes the returned closures.
func verifyDynamicShortcutContentVersions(defaults: UserDefaults) throws {
    let suite = "org.keylane.tests.dynamic-shortcut-content." + UUID().uuidString
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    let key = Shortcut(key: 2, modifiers: 2048)
    let link = Quicklink(title: "Synthetic reference", template: "https://example.invalid/first")
    let links = QuicklinksSyncParticipant(defaults: preferences), layouts = LayoutsSyncParticipant(defaults: preferences)
    try QuicklinkLibrary(links: [link]).save(to: preferences)
    var entry = WindowLayoutEntry(bundleID: "org.keylane.tests.synthetic-window"); entry.argument = .quicklink(link.id)
    var layout = CustomWindowAction(windows: [entry]); layout.name = "Synthetic layout"
    let layoutID = ShortcutContentTrust.windowPrefix + layout.id.uuidString
    try WindowActionsArchive(actions: [layout]).save(to: preferences)
    let saved: [String: Shortcut] = [link.id: key, layoutID: .init(key: 3, modifiers: 2048), "synthetic-static-action": .init(key: 4, modifiers: 2048)]
    preferences.set(try SyncHash.encode(saved), forKey: "shortcuts")
    let inbox = SyncedShortcutInbox(defaults: preferences), trust = ShortcutContentTrust(defaults: preferences)
    let module = LauncherModule(id: .init(rawValue: "keylane.synthetic-content-fixture"), commands: [
        .init(declaration: .init(id: .init(rawValue: "synthetic-static-action"), title: "Synthetic static", detail: "Synthetic", symbol: "circle", keywords: [], destination: .action), execute: { _ in })
    ], providers: [
        .init(namespace: .prefix("quicklink:"), entries: { _ in [] }, resolve: { _, _ in { } }),
        .init(namespace: .prefix(ShortcutContentTrust.windowPrefix), entries: { _ in [] }, resolve: { _, _ in { } })
    ])
    let registry = try LauncherModuleRegistry(modules: [module], preferences: preferences)
    let command = CommandID(rawValue: link.id), windowCommand = CommandID(rawValue: layoutID)
    try check(registry.shortcutScope(for: command) == .unavailable)
    try check(registry.resolve(command, origin: .shortcut, navigate: { _ in }) == nil)
    try check(registry.resolve(command, origin: .search, navigate: { _ in }) != nil)
    try check(registry.shortcutScope(for: .init(rawValue: "synthetic-static-action")) == .native)
    // Ordinary command-list recording saves only the chord. It never reviews content.
    for chord in [key, Shortcut(key: 5, modifiers: 2048)] {
        var recording = try inbox.activeBindings(); recording[link.id] = chord
        try inbox.saveLocal(recording, touched: [link.id]) { effective in
            try check(effective[link.id] == nil && effective[layoutID] == nil)
            try check(effective["synthetic-static-action"] != nil)
        }
        try check(try inbox.activeBindings()[link.id] == chord)
        let reopened = try LauncherModuleRegistry(modules: [module], preferences: preferences)
        try check(reopened.shortcutScope(for: command) == .unavailable)
        try check(reopened.resolve(command, origin: .shortcut, navigate: { _ in }) == nil)
    }
    let wireBefore = try CommandsSyncParticipant(defaults: preferences).snapshot().values
    for candidate in try inbox.pending() { _ = try inbox.approve(candidate) { _ in } }
    try check(try CommandsSyncParticipant(defaults: preferences).snapshot().values == wireBefore)
    guard case .contentVersion = registry.shortcutScope(for: command) else { throw SyncFixtureFailure(line: #line) }
    let recognized = try trust.current(link.id)!.version
    var recording = try inbox.activeBindings(); recording[link.id] = key
    try inbox.saveLocal(recording, touched: [link.id]) { effective in
        try check(effective[link.id] == key && trust.approvedVersion(link.id) == recognized)
    }
    let queuedScope = registry.shortcutScope(for: command)
    try check(registry.resolve(command, origin: .shortcut, navigate: { _ in }) != nil)
    let restarted = try LauncherModuleRegistry(modules: [module], preferences: preferences)
    try check(restarted.shortcutScope(for: command) == queuedScope)
    let oldBindingBytes = preferences.data(forKey: "shortcuts")
    var changed = link; changed.template = "https://example.invalid/second"
    try links.apply(id: link.id, data: SyncHash.encode(changed))
    try check(registry.shortcutScope(for: command) == .unavailable && registry.shortcutScope(for: windowCommand) == .unavailable)
    try check(queuedScope != registry.shortcutScope(for: command)) // Enqueue uses this exact scoped equality check.
    try check(registry.resolve(command, origin: .shortcut, navigate: { _ in }) == nil)
    try check(registry.resolve(command, origin: .search, navigate: { _ in }) != nil)
    try check(preferences.data(forKey: "shortcuts") == oldBindingBytes)
    // Remote content arrives after the recorder captured its map; a same-key save
    // and a changed-key save must both stay unrecognized, including dependencies.
    for chord in [key, Shortcut(key: 5, modifiers: 2048)] {
        recording[link.id] = chord
        try inbox.saveLocal(recording, touched: [link.id]) { effective in
            try check(effective[link.id] == nil && effective[layoutID] == nil)
        }
        try check(registry.resolve(command, origin: .shortcut, navigate: { _ in }) == nil)
        try check(trust.approvedVersion(link.id) == nil)
        try check(try SyncedShortcutInbox(defaults: preferences).pending().contains { $0.command == link.id })
    }
    let controller = CloudSyncController(model: nil, defaults: preferences)
    controller.refreshShortcutInbox()
    let showing = try inbox.pending().first { $0.command == link.id }!
    controller.reviewShortcut(showing)
    try check(controller.shortcutReviewText(showing).contains(changed.template))
    try check(controller.shortcutPendingDetail(showing).contains("已暂停"))
    changed.openingApplicationID = "org.keylane.tests.synthetic-handler"
    try links.apply(id: link.id, data: SyncHash.encode(changed))
    do { _ = try inbox.approve(controller.shortcutApproval!) { _ in throw SyncFixtureFailure(line: #line) }; throw SyncFixtureFailure(line: #line) }
    catch SyncError.cancelled { }
    for candidate in try inbox.pending() { _ = try inbox.approve(candidate) { _ in } }
    try check(trust.approvedVersion(link.id, payload: ShortcutContentTrust.linkPayload(link)) == nil)
    try check(trust.approvedVersion(link.id, payload: ShortcutContentTrust.linkPayload(changed)) != nil)
    try layouts.apply(id: layout.id.uuidString, data: nil)
    try layouts.apply(id: layout.id.uuidString, data: SyncHash.encode(layout))
    try check(restarted.shortcutScope(for: windowCommand) == .unavailable)
    try links.apply(id: link.id, data: nil)
    try links.apply(id: link.id, data: SyncHash.encode(link))
    try check(restarted.shortcutScope(for: command) == .unavailable)
    for participant in [links as SyncParticipant, layouts as SyncParticipant, CommandsSyncParticipant(defaults: preferences)] {
        for data in try participant.snapshot().values.values {
            let text = String(decoding: data, as: UTF8.self)
            try check(!text.contains("contentVersion") && !text.contains("generation") && !text.contains("approvals"))
        }
    }
    print("Dynamic shortcut production registry/participants passed: content-scoped resolution, queued-scope revocation, unchanged static/search paths, dependency invalidation, immutable confirmation, ordinary recording isolation and restart; no handler invoked")
}

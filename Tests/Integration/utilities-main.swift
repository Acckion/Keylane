import AppKit
import Contacts
import Darwin
import KeylaneCore

let shortcutController = SystemShortcutsController(loadsIcons: false)
if CommandLine.arguments.dropFirst() == [DictionaryProcess.argument] { DictionaryProcess.run() }

func wait(_ description: String, _ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(20)
    while !condition(), Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.04)) }
    precondition(condition(), description)
}
let identifier = UUID().uuidString
if ProcessInfo.processInfo.environment["KEYLANE_UTILITIES_FIXTURE_ONLY"] != "1" {
    shortcutController.refresh(force: true)
    wait("native Shortcuts listing") { !shortcutController.loading }
    precondition(shortcutController.message.isEmpty && !shortcutController.entries.isEmpty)
    precondition(!shortcutController.entries.contains { $0.id == identifier })
    shortcutController.run(identifier)
    wait("native missing shortcut") { shortcutController.runningID == nil }
    precondition(shortcutController.executionMessage.contains("退出码"))
}
precondition(DictionaryController.definition(for: "apple")?.isEmpty == false)
precondition(DictionaryController.definition(for: "zzzzkeylanenotawordqzx") == nil)
let realDictionary = DictionaryController()
for term in ["apple", "苹果"] {
    realDictionary.search(term)
    wait("system dictionary lookup") { !realDictionary.loading }
    let matched = realDictionary.definition?.isEmpty == false
    if term == "apple" { precondition(matched) }
    print("Dictionary Services \(term): \(matched ? "matched" : "no match in active sources")")
}
let dictionary = DictionaryController { term in
    if term == "first" { Thread.sleep(forTimeInterval: 0.30) }
    return term == "missing" ? nil : "Definition for \(term)"
}
let dictionaryBoard = NSPasteboard.withUniqueName()
defer { dictionaryBoard.releaseGlobally() }
dictionary.search("first")
RunLoop.current.run(until: Date().addingTimeInterval(0.20))
dictionary.search("  中文  ")
precondition(dictionary.loading && !dictionary.canSubmit)
precondition(!dictionary.copyDefinition(for: "first", to: dictionaryBoard))
wait("latest dictionary query") { !dictionary.loading }
precondition(dictionary.term == "中文" && dictionary.definition == "Definition for 中文")
precondition(dictionary.copyDefinition(for: "中文", to: dictionaryBoard))
precondition(dictionaryBoard.string(forType: .string) == "Definition for 中文")
dictionary.search("missing")
wait("dictionary no match") { !dictionary.loading }
precondition(dictionary.canSubmit && dictionary.definition == nil)
dictionary.search(String(repeating: "词", count: 257))
precondition(dictionary.termTooLong && !dictionary.canSubmit && dictionary.definition == nil)
dictionary.search("first")
dictionary.search(" \n ")
precondition(dictionary.term.isEmpty && !dictionary.loading && dictionary.definition == nil)
dictionary.search("reopen")
wait("dictionary reopened") { !dictionary.loading }
precondition(dictionary.definition == "Definition for reopen")
precondition(!dictionary.copyDefinition(for: "中文", to: dictionaryBoard))
precondition(dictionaryBoard.string(forType: .string) == "Definition for 中文")
let termWithReservedCharacters = "中文 / café?#%"
let dictionaryURL = DictionaryController.dictionaryURL(for: termWithReservedCharacters)!
precondition(dictionaryURL.scheme == "dict" && dictionaryURL.query == nil && dictionaryURL.fragment == nil)
precondition(URLComponents(url: dictionaryURL, resolvingAgainstBaseURL: false)?.path == termWithReservedCharacters)
print("PASS Dictionary: latest query, cancel/reopen, missing and long input, encoded URL and isolated pasteboard")
let firstLookupStarted = DispatchSemaphore(value: 0)
let cancellableDictionary = DictionaryController { term, request in
    if term == "obsolete" {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["5"]
        try! request.launch(child)
        defer { request.finished() }
        firstLookupStarted.signal()
        child.waitUntilExit()
        precondition(request.isCancelled && child.terminationReason == .uncaughtSignal)
    }
    return [.init(word: term, entries: [.plain(term)])]
}
cancellableDictionary.search("obsolete")
precondition(firstLookupStarted.wait(timeout: .now() + 3) == .success)
cancellableDictionary.search("replacement")
wait("replacement starts after the cancelled child exits") { !cancellableDictionary.loading }
precondition(cancellableDictionary.selected?.word == "replacement")
print("PASS Dictionary: replacing a running query terminates its child process")

let record = CNMutableContact()
record.givenName = "示例"
record.familyName = "测试"
record.organizationName = "Fixture"
record.phoneNumbers = [CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: "+1 555 0100"))]
record.emailAddresses = [CNLabeledValue(label: CNLabelHome, value: "fixture@example.invalid" as NSString)]
record.emailAddresses.insert(CNLabeledValue(label: CNLabelHome, value: " " as NSString), at: 0)
let summary = ContactSummary(contact: record)
precondition(summary.searchable.contains("15550100") && summary.emails == ["fixture@example.invalid"])
let namesake = CNMutableContact()
namesake.givenName = record.givenName
namesake.familyName = record.familyName
namesake.organizationName = "Namesake"
let duplicate = ContactSummary(contact: namesake)
let empty = ContactSummary(contact: CNMutableContact())
precondition(summary.name == duplicate.name && summary.id != duplicate.id && summary.listDetail != duplicate.listDetail)
precondition(empty.firstValue == nil && empty.listDetail.isEmpty)
precondition(summary.initials == "测" && ContactSummary.section(for: summary.sortName(.familyName)) == "#")
precondition(summary.phoneFields.first?.label == CNLabeledValue<CNPhoneNumber>.localizedString(forLabel: CNLabelPhoneNumberMobile))
let contactBoard = NSPasteboard.withUniqueName()
defer { contactBoard.releaseGlobally() }

final class ContactFixture {
    private let lock = NSLock()
    private var response: () throws -> [ContactSummary] = { [] }
    func set(_ response: @escaping () throws -> [ContactSummary]) {
        lock.lock()
        self.response = response
        lock.unlock()
    }
    func load() throws -> [ContactSummary] {
        lock.lock()
        let response = self.response
        lock.unlock()
        return try response()
    }
}

let fixtureContacts = ContactFixture()
var contactAccess: CNAuthorizationStatus = .denied
let notifications = NotificationCenter()
let contactDefaultsName = "org.keylane.tests.contacts." + UUID().uuidString
let contactDefaults = UserDefaults(suiteName: contactDefaultsName)!
defer { contactDefaults.removePersistentDomain(forName: contactDefaultsName) }
let contacts = ContactsController(authorizationStatus: { contactAccess },
                                  loadContacts: fixtureContacts.load, notifications: notifications, defaults: contactDefaults)
fixtureContacts.set { preconditionFailure("A denied request must not read contacts") }
contacts.start()
precondition(contacts.access == .denied && contacts.visible.isEmpty && !contacts.loading)
contactAccess = .authorized
fixtureContacts.set { [summary, duplicate, empty] }
notifications.post(name: .CNContactStoreDidChange, object: nil)
wait("Contact notification refreshes fixtures") { !contacts.loading && contacts.visible.count == 3 }
contacts.query = "测试 fixture 5550100"
precondition(contacts.selected?.id == summary.id)
contacts.query = "FIXTURE@EXAMPLE.INVALID"
precondition(contacts.selected?.id == summary.id)
let phone = summary.phones[0]
let email = summary.emails[0]
precondition(contacts.copy(phone, for: summary.id, to: contactBoard))
precondition(contactBoard.string(forType: .string) == phone)
precondition(contacts.copy(email, for: summary.id, to: contactBoard))
precondition(contactBoard.string(forType: .string) == email)
contacts.query = "测试"
precondition(contacts.visible.count == 2)
contacts.select(duplicate.id)
precondition(contacts.selected?.id == duplicate.id)
precondition(!contacts.copy(email, for: summary.id, to: contactBoard))
contacts.query = "fixture"
contacts.select(duplicate.id)
precondition(contacts.selected?.id == summary.id)
precondition(contacts.copy(summary.name, for: summary.id, to: contactBoard))
precondition(contactBoard.string(forType: .string) == summary.name)

let accentedContact = CNMutableContact()
accentedContact.givenName = "Émile"
accentedContact.familyName = "Zola"
let accented = ContactSummary(contact: accentedContact)
let englishContact = CNMutableContact()
englishContact.givenName = "Zoe"
englishContact.familyName = "Anders"
let english = ContactSummary(contact: englishContact)
fixtureContacts.set { [accented, english, summary] }
contacts.query = ""
contacts.refresh()
wait("Contact sorting fixtures") { !contacts.loading && contacts.visible.map(\.id) == [summary.id, english.id, accented.id] }
contacts.select(english.id)
contacts.sortOrder = .givenName
precondition(contacts.visible.map(\.id) == [summary.id, accented.id, english.id])
precondition(contacts.selectedID == english.id)
precondition(ContactSummary.section(for: accented.sortName(.givenName)) == "E")
precondition(ContactsController(defaults: contactDefaults).sortOrder == .givenName)

let loadStarted = DispatchSemaphore(value: 0)
let unblock = DispatchSemaphore(value: 0)
fixtureContacts.set {
    loadStarted.signal()
    precondition(unblock.wait(timeout: .now() + 5) == .success)
    return [summary]
}
contacts.refresh()
precondition(loadStarted.wait(timeout: .now() + 5) == .success)
fixtureContacts.set { [duplicate] }
contacts.query = "Namesake"
notifications.post(name: .CNContactStoreDidChange, object: nil)
wait("Latest contact refresh wins") { !contacts.loading && contacts.selected?.id == duplicate.id }
unblock.signal()
RunLoop.current.run(until: Date().addingTimeInterval(0.15))
precondition(contacts.selected?.id == duplicate.id)

fixtureContacts.set { throw CocoaError(.fileReadUnknown) }
contacts.refresh()
wait("Read failure clears contacts") { !contacts.loading && !contacts.error.isEmpty }
precondition(contacts.visible.isEmpty && contacts.selected == nil)
contacts.stop()
precondition(contacts.error.isEmpty)
fixtureContacts.set { [summary] }
contacts.query = "fixture"
contacts.start()
wait("Contacts reopen") { !contacts.loading && contacts.selected?.id == summary.id }
contactAccess = .denied
precondition(!contacts.copy(email, for: summary.id, to: contactBoard))
precondition(contacts.visible.isEmpty && contacts.selected == nil && contacts.access == .denied)
precondition(contactBoard.string(forType: .string) == summary.name)

contactAccess = .authorized
fixtureContacts.set {
    loadStarted.signal()
    precondition(unblock.wait(timeout: .now() + 5) == .success)
    return [summary]
}
contacts.refresh()
precondition(loadStarted.wait(timeout: .now() + 5) == .success)
contactAccess = .restricted
unblock.signal()
wait("Revocation during load discards pending data") { !contacts.loading && contacts.access == .restricted }
precondition(contacts.visible.isEmpty && contacts.selected == nil)

contactAccess = .authorized
contacts.refresh()
precondition(loadStarted.wait(timeout: .now() + 5) == .success)
contacts.stop()
unblock.signal()
RunLoop.current.run(until: Date().addingTimeInterval(0.15))
precondition(contacts.visible.isEmpty && contacts.selected == nil && !contacts.loading)
print("PASS Contacts: multi-field queries, namesakes, blank fields, name sorting, grouping, exact copy, refresh, failures, cancellation, reopen and revoked access")
let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("KeylaneShortcutsLifecycle-" + UUID().uuidString)
try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: scratch) }
let executable = scratch.appendingPathComponent("shortcuts-fixture")
let pidFile = scratch.appendingPathComponent("pid")
let catalog = scratch.appendingPathComponent("catalog")
let exitCode = scratch.appendingPathComponent("exit-code")
let secondIdentifier = UUID().uuidString
let firstFolder = UUID().uuidString
let secondFolder = UUID().uuidString
let folderList = scratch.appendingPathComponent("folders")
let firstMembers = scratch.appendingPathComponent(firstFolder)
let secondMembers = scratch.appendingPathComponent(secondFolder)
try "Work (\(firstFolder))\nPersonal (\(secondFolder))\n".write(to: folderList, atomically: true, encoding: .utf8)
try "Synthetic shortcut (\(identifier))\n".write(to: firstMembers, atomically: true, encoding: .utf8)
try "".write(to: secondMembers, atomically: true, encoding: .utf8)
try "Synthetic shortcut (\(identifier))\n".write(to: catalog, atomically: true, encoding: .utf8)
try """
#!/bin/sh
case "$1" in
list)
    case "$2" in
        --folders) /bin/cat '\(folderList.path)' ;;
        --folder-name) /bin/cat '\(scratch.path)'/"$3" ;;
        *) /bin/cat '\(catalog.path)' ;;
    esac
    ;;
run)
    printf '%s\\n' "$$" > '\(pidFile.path)'
    if [ ! -e '\(exitCode.path)' ]; then exec /bin/sleep 30; fi
    exit "$(/bin/cat '\(exitCode.path)')"
    ;;
esac
""".write(to: executable, atomically: true, encoding: .utf8)
try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
// Opt-in GUI check. Leave a user's already-open Shortcuts session untouched.
if ProcessInfo.processInfo.environment["KEYLANE_VERIFY_SHORTCUTS_NO_APP_LAUNCH"] == "1" {
    precondition(ShortcutIconReader.runningApplication() == nil, "Close Shortcuts before running the no-launch check")
    let workspace = NSWorkspace.shared.notificationCenter
    var launched = false
    let observation = workspace.addObserver(forName: NSWorkspace.didLaunchApplicationNotification,
                                            object: nil, queue: .main) { notification in
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        if app?.bundleIdentifier == ShortcutIconReader.bundleIdentifier { launched = true }
    }
    defer { workspace.removeObserver(observation) }
    let artworkFixture = SystemShortcutsController(active: false, executable: executable)
    artworkFixture.start()
    wait("catalog loads while Shortcuts is closed") { artworkFixture.entries.count == 1 && !artworkFixture.loading }
    artworkFixture.launcherShown()
    wait("Launcher refresh finishes") { !artworkFixture.loading }
    artworkFixture.refresh(force: true)
    wait("Settings refresh finishes") { !artworkFixture.loading }
    RunLoop.current.run(until: Date().addingTimeInterval(2))
    precondition(!launched && ShortcutIconReader.runningApplication() == nil, "Reading artwork must not launch Shortcuts")
    precondition(artworkFixture.icons.isEmpty, "Fallback artwork while Shortcuts is closed")
    artworkFixture.stop()
    print("PASS Shortcuts stayed closed during startup, Launcher refresh, and Settings refresh with artwork enabled")
}

let fixture = SystemShortcutsController(loadsIcons: false, active: false, executable: executable)
fixture.refresh(force: true)
precondition(!fixture.loading && fixture.entries.isEmpty)
fixture.start()
wait("synthetic Shortcuts listing") { fixture.entries.count == 1 }
try """
Duplicate (\(identifier))
Duplicate (\(secondIdentifier))
""".write(to: catalog, atomically: true, encoding: .utf8)
fixture.launcherShown()
wait("catalog adds duplicate title with distinct IDs") { fixture.entries.count == 2 }
precondition(fixture.duplicateTitles == ["Duplicate"])
precondition(fixture.entries.map(\.id) == [identifier, secondIdentifier].sorted())
let commandID = fixture.entries.first { $0.id == identifier }!.commandID
precondition(fixture.folders == nil, "Launcher refreshes should not query folder membership")
fixture.refreshFolders()
wait("synthetic Shortcuts folders") { fixture.folders != nil }
let grouped = SystemShortcutFolder.sections(fixture.folders!, shortcuts: fixture.entries)
precondition(grouped.map(\.name) == ["Work", "未分类"])
precondition(grouped.map { $0.shortcuts.map(\.id) } == [[identifier], [secondIdentifier]])

try "Work (\(firstFolder))\nRenamed Folder (\(secondFolder))\n".write(to: folderList, atomically: true, encoding: .utf8)
try "".write(to: firstMembers, atomically: true, encoding: .utf8)
try "Duplicate (\(identifier))\n".write(to: secondMembers, atomically: true, encoding: .utf8)
fixture.refreshFolders()
wait("folder renamed and membership changed") { fixture.folders?.first?.name == "Renamed Folder" }
let moved = SystemShortcutFolder.sections(fixture.folders!, shortcuts: fixture.entries)
precondition(moved.first?.id == secondFolder && moved.first?.shortcuts.map(\.commandID) == [commandID])

try FileManager.default.removeItem(at: firstMembers)
fixture.refreshFolders()
wait("unavailable folder listing leaves shortcuts available") { fixture.folders == nil }
precondition(fixture.entries.count == 2)

try "Renamed (\(identifier))\n".write(to: catalog, atomically: true, encoding: .utf8)
fixture.launcherShown()
wait("catalog removes old shortcut and preserves renamed identity") { fixture.entries.map(\.name) == ["Renamed"] }
precondition(fixture.entries.first?.commandID == commandID && fixture.duplicateTitles.isEmpty)
fixture.launcherHidden()
var feedback: [SystemShortcutsController.RunStatus] = []
fixture.run(identifier) { feedback.append($0) }
wait("synthetic workflow launch") { FileManager.default.fileExists(atPath: pidFile.path) }
let pid = pid_t(try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))!
fixture.run(identifier) { feedback.append($0) }
precondition(feedback == [.started, .busy] && fixture.runningID == identifier)
fixture.stop()
wait("synthetic workflow termination") { kill(pid, 0) == -1 }
precondition(fixture.entries.isEmpty && fixture.runningID == nil && fixture.executionMessage.isEmpty)
fixture.start()
wait("synthetic Shortcuts listing") { fixture.entries.count == 1 }
let outcomes: [(Int, SystemShortcutsController.RunStatus)] = [(0, .completed), (7, .failed(7))]
for (code, expected) in outcomes {
    try String(code).write(to: exitCode, atomically: true, encoding: .utf8)
    feedback = []
    fixture.run(identifier) { feedback.append($0) }
    wait("synthetic exit status \(code)") { fixture.runningID == nil }
    precondition(feedback == [.started, expected])
}
fixture.stop()
print("PASS Shortcuts UUID across rename, folder grouping and moves, unfiled shortcuts, failure fallback, and execution lifecycle")
print("PASS system Dictionary lookup and empty result")

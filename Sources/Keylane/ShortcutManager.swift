import AppKit
import ApplicationServices
import Carbon
import KeylaneCore

enum ShortcutRegistrationScope: Equatable {
    case native
    case unavailable
    case extensionActivation(UUID)
}

final class ShortcutManager {
    private struct Registration {
        let id: UInt32
        let reference: EventHotKeyRef?
        let shortcut: Shortcut
        let scope: ShortcutRegistrationScope
        var usesPhysicalTap: Bool { reference == nil && shortcut.gesture == nil }
    }

    private var registrations: [String: Registration] = [:]
    private var specs: [String: Shortcut] = [:]
    private var ids: [UInt32: String] = [:]
    private var handler: EventHandlerRef?
    private var nextID: UInt32 = 1
    var fired: ((String) -> Void)?
    var released: ((String) -> Void)?
    var scopeForAction: (String) -> ShortcutRegistrationScope = { _ in .native }
    private var suspended = false
    private let gestures = ModifierGestureMonitor()
    private var gestureEpoch = UUID()
    private var readsRawKeyboard = false
    private let physicalTap = PhysicalShortcutEventTap()

    var gestureDispatchSuspended: Bool { suspended }

    func usePreHyperKeyboardEvents(_ enabled: Bool) {
        guard readsRawKeyboard != enabled else { return }
        readsRawKeyboard = enabled
        if !suspended { refreshGestures() }
    }

    func observePreHyperKeyboard(_ event: NSEvent) {
        guard !suspended else { return }
        gestures.observeRawKeyboard(event)
    }

    func resetPreHyperKeyboard() {
        if readsRawKeyboard { gestures.invalidate() }
    }

    private func refreshGestures() {
        stopGestureSession()
        gestures.configure(Set(registrations.values.compactMap { $0.shortcut.gesture }), readsRawKeyboard: readsRawKeyboard)
        if !registrations.values.contains(where: { $0.usesPhysicalTap }) { physicalTap.stop() }
    }

    private func dispatchGesture(_ signal: ModifierShortcutTracker.Signal) {
        let gesture: ModifierShortcutGesture
        let sendsPress: Bool
        let sendsRelease: Bool
        switch signal {
        case .pulse(let value): gesture = value; sendsPress = true; sendsRelease = true
        case .press(let value): gesture = value; sendsPress = true; sendsRelease = false
        case .release(let value): gesture = value; sendsPress = false; sendsRelease = true
        }
        guard let registration = registrations.values.first(where: { $0.shortcut.gesture?.overlaps(gesture) == true }) else { return }
        let epoch = gestureEpoch
        if sendsPress { _ = enqueue(id: registration.id, gestureEpoch: epoch) }
        if sendsRelease { _ = enqueue(id: registration.id, release: true, gestureEpoch: epoch) }
    }

    init() {
        gestures.signal = { [weak self] in self?.dispatchGesture($0) }
        physicalTap.match = { [weak self] shortcut, held in
            guard let self, !self.suspended, AXIsProcessTrusted(),
                  let (action, registration) = self.registrations.first(where: {
                      $0.value.usesPhysicalTap && $0.value.shortcut.matchesPhysicalChord(shortcut, held: held)
                  }),
                  registration.scope == self.scopeForAction(action) else { return nil }
            self.gestures.interrupt()
            return registration.id
        }
        physicalTap.dispatch = { [weak self] id, release in
            guard let self else { return }
            _ = self.enqueue(id: id, release: release, gestureEpoch: self.gestureEpoch)
        }
        var types = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<ShortcutManager>.fromOpaque(context).takeUnretainedValue()
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == 0x4B4C414E, let action = owner.ids[id.id],
                  owner.registrations[action]?.reference != nil,
                  owner.enqueue(id: id.id, release: GetEventKind(event) == UInt32(kEventHotKeyReleased)) else { return OSStatus(eventNotHandledErr) }
            return noErr
        }, types.count, &types, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    deinit { stop() }

    func enqueue(id: UInt32, release: Bool = false, gestureEpoch: UUID? = nil) -> Bool {
        guard let action = ids[id], let queued = registrations[action] else { return false }
        let inputGeneration = physicalTap.inputGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, self.ids[id] == action, let registration = self.registrations[action],
                  registration.id == id, registration.scope == queued.scope,
                  registration.scope == self.scopeForAction(action) else { return }
            if queued.usesPhysicalTap && !release && self.physicalTap.inputGeneration != inputGeneration { return }
            if let gestureEpoch {
                guard self.gestureEpoch == gestureEpoch else { return }
                if !release && (!AXIsProcessTrusted() || IsSecureEventInputEnabled()) { return }
            }
            if release { self.released?(action) }
            else { self.fired?(action) }
        }
        return true
    }

    /// Register replacements before removing existing shortcuts, retaining the old set on failure.
    func apply(_ proposed: [String: Shortcut]) throws {
        if let reason = ShortcutValidation.conflict(in: proposed) { throw Failure(reason) }
        if suspended { specs = proposed; return }
        let existingByShortcut = Dictionary(uniqueKeysWithValues: registrations.values.map { ($0.shortcut, $0) })
        var additions: [String: Registration] = [:]
        var created: [Registration] = []
        do {
            for action in proposed.keys.sorted() {
                guard let shortcut = proposed[action], specs[action] != shortcut else { continue }
                let scope = scopeForAction(action)
                guard scope != .unavailable else { continue }
                if let existing = existingByShortcut[shortcut],
                   existing.usesPhysicalTap == usesPhysicalTap(shortcut, for: action) {
                    // Carbon registers the chord. Its destination can change without releasing it.
                    additions[action] = Registration(id: existing.id, reference: existing.reference,
                                                     shortcut: shortcut, scope: scope)
                } else {
                    let registration = try register(shortcut, for: action, scope: scope)
                    additions[action] = registration
                    created.append(registration)
                }
            }
        } catch {
            created.forEach { if let reference = $0.reference { UnregisterEventHotKey(reference) } }
            if !registrations.values.contains(where: { $0.usesPhysicalTap }) { physicalTap.stop() }
            throw error
        }
        let gestureBindingsChanged = proposed["clipboard"] != specs["clipboard"]
            || proposed.filter { $0.value.needsEventMonitor } != specs.filter { $0.value.needsEventMonitor }
        if gestureBindingsChanged { stopGestureSession() }
        let transferred = Set(additions.values.map(\.id))
        for (action, registration) in Array(registrations) where proposed[action] != specs[action] {
            if transferred.contains(registration.id) {
                registrations.removeValue(forKey: action)
            } else {
                unregister(action)
            }
        }
        additions.forEach { track($0.value, for: $0.key) }
        specs = proposed
        if gestureBindingsChanged { refreshGestures() }
    }

    /// Restore independent bindings even when one is invalid or reserved by another app.
    func restore(_ saved: [String: Shortcut]) throws {
        suspend()
        suspended = false
        defer { NotificationCenter.default.post(name: .init("KeylaneShortcutsSuspended"), object: nil, userInfo: ["suspended": false]) }
        specs = saved
        defer { refreshGestures() }
        try registerMissing(saved)
    }

    /// Revoke old extension registrations before attempting to restore their saved bindings.
    func refreshExtensions() throws {
        guard !suspended else { return }
        removeStaleRegistrations()
        defer { refreshGestures() }
        try registerMissing(specs.filter { action, _ in
            if case .extensionActivation = scopeForAction(action) { return true }
            return false
        })
    }

    func removeStaleRegistrations() {
        let stale = registrations.filter { $0.value.scope != scopeForAction($0.key) }
        let gesturesChanged = stale.values.contains { $0.shortcut.needsEventMonitor || $0.usesPhysicalTap }
        if gesturesChanged { stopGestureSession() }
        stale.keys.forEach(unregister)
        if gesturesChanged { refreshGestures() }
    }

    func retryModifierGestures() throws {
        guard !suspended else { return }
        defer { refreshGestures() }
        try registerMissing(specs.filter { $0.value.needsEventMonitor })
    }

    private func registerMissing(_ saved: [String: Shortcut]) throws {
        var registered = Set(registrations.values.map(\.shortcut))
        var failures: [String] = []
        let actions = (saved["launcher"] == nil ? [] : ["launcher"]) + saved.keys.filter { $0 != "launcher" }.sorted()
        for action in actions {
            guard registrations[action] == nil, let shortcut = saved[action] else { continue }
            let scope = scopeForAction(action)
            guard scope != .unavailable else { continue }
            do {
                if let reason = ShortcutValidation.conflict(in: [action: shortcut]) { throw Failure(reason) }
                guard !registered.contains(where: { $0.overlaps(shortcut) }) else { throw Failure("快捷键与已恢复的绑定重复。") }
                track(try register(shortcut, for: action, scope: scope), for: action)
                registered.insert(shortcut)
            } catch {
                failures.append("\(action)：\(error.localizedDescription)")
            }
        }
        if !failures.isEmpty { throw Failure("部分快捷键未能恢复：\n" + failures.joined(separator: "\n")) }
    }

    private func usesPhysicalTap(_ shortcut: Shortcut, for action: String) -> Bool {
        shortcut.usesPhysicalKeyDown(for: action, trusted: AXIsProcessTrusted(), start: physicalTap.start)
    }

    private func register(_ shortcut: Shortcut, for action: String, scope: ShortcutRegistrationScope) throws -> Registration {
        var reference: EventHotKeyRef?
        let id = nextID
        nextID += 1
        if shortcut.needsEventMonitor {
            guard AXIsProcessTrusted() else { throw Failure("修饰键手势需要在系统设置中授予辅助功能权限。") }
            if shortcut.needsPhysicalChordMonitor, !physicalTap.start() {
                throw Failure("无法监听 Fn 或区分左右的快捷键，请检查辅助功能与输入监控。")
            }
            return Registration(id: id, reference: nil, shortcut: shortcut, scope: scope)
        }
        // For ⌘⇧V require a fresh V key-down. Modifier transitions, including
        // those while V is held, must never activate clipboard history.
        if usesPhysicalTap(shortcut, for: action) {
            return Registration(id: id, reference: nil, shortcut: shortcut, scope: scope)
        }
        let result = RegisterEventHotKey(shortcut.key, shortcut.modifiers, EventHotKeyID(signature: 0x4B4C414E, id: id),
                                         GetApplicationEventTarget(), 0, &reference)
        guard result == noErr, let reference else { throw Failure(ShortcutMapConversion.registrationError(result)) }
        return Registration(id: id, reference: reference, shortcut: shortcut, scope: scope)
    }

    private func track(_ registration: Registration, for action: String) {
        registrations[action] = registration
        ids[registration.id] = action
    }

    private func unregister(_ action: String) {
        guard let registration = registrations.removeValue(forKey: action) else { return }
        ids.removeValue(forKey: registration.id)
        if let reference = registration.reference { UnregisterEventHotKey(reference) }
    }

    private func stopGestureSession() {
        // Invalidate queued presses while allowing currently active holds to end.
        physicalTap.releaseActive { [weak self] id in
            guard let self, let action = self.ids[id] else { return }
            self.released?(action)
        }
        gestureEpoch = UUID()
        // Release an active hold before registrations are replaced/suspended.
        gestures.signal = { [weak self] signal in
            guard let self, case .release(let gesture) = signal,
                  let (action, _) = self.registrations.first(where: { $0.value.shortcut.gesture?.overlaps(gesture) == true }) else { return }
            self.released?(action)
        }
        gestures.stop()
        gestures.signal = { [weak self] in self?.dispatchGesture($0) }
    }

    func suspend() {
        stopGestureSession()
        for action in Array(registrations.keys) { unregister(action) }
        suspended = true
        physicalTap.stop()
        NotificationCenter.default.post(name: .init("KeylaneShortcutsSuspended"), object: nil, userInfo: ["suspended": true])
    }

    func resume() throws { try restore(specs) }
    func stop() { suspend(); if let handler { RemoveEventHandler(handler) }; handler = nil }
    struct Failure: LocalizedError { let errorDescription: String?; init(_ text: String) { errorDescription = text } }
}
extension Shortcut {
    // Decide at registration only. Never switch to Carbon in response to Secure Input.
    func usesPhysicalKeyDown(for action: String, trusted: Bool, start: () -> Bool) -> Bool {
        needsPhysicalChordMonitor || (action == "clipboard" && gesture == nil && trusted && start())
    }

    var label: String { keycaps.joined() }
    var keycaps: [String] {
        if let gesture { return gesture.keycaps }
        let names: [UInt32:String] = [0:"A",1:"S",2:"D",3:"F",4:"H",5:"G",6:"Z",7:"X",8:"C",9:"V",11:"B",12:"Q",13:"W",14:"E",15:"R",16:"Y",17:"T",18:"1",19:"2",20:"3",21:"4",22:"6",23:"5",24:"=",25:"9",26:"7",27:"−",28:"8",29:"0",30:"]",31:"O",32:"U",33:"[",34:"I",35:"P",36:"↩",37:"L",38:"J",39:"'",40:"K",41:";",42:"\\",43:",",44:"/",45:"N",46:"M",47:".",48:"⇥",49:"Space",50:"`",51:"⌫",53:"Esc",96:"F5",97:"F6",98:"F7",99:"F3",100:"F8",101:"F9",103:"F11",109:"F10",111:"F12",118:"F4",120:"F2",122:"F1",123:"←",124:"→",125:"↓",126:"↑"]
        let extended: [UInt32: String] = [105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18"]
        return Self.modifierKeycaps(modifiers, sides: modifierSides) + [names[key] ?? extended[key] ?? "Key \(key)"]
    }
    static func modifierKeycaps(_ modifiers: UInt32, sides: [ShortcutModifierFamily: ShortcutModifierSide]? = nil) -> [String] {
        let caps = ShortcutModifierFamily.allCases.compactMap { family in
            modifiers & family.rawValue == 0 ? nil : family.keycap(side: sides?[family] ?? .either)
        }
        return (modifiers & fnMask == 0 ? [] : ["Fn"]) + caps
    }
    init(event: NSEvent, physicalFn: Bool? = nil) {
        let fn = physicalFn ?? CGEventSource.keyState(.hidSystemState, key: PhysicalModifier.fn.rawValue)
        self.init(key: UInt32(event.keyCode), modifiers: Self.modifierMask(event.modifierFlags, physicalFn: fn))
    }
    static func modifierMask(_ flags: NSEvent.ModifierFlags, physicalFn: Bool) -> UInt32 {
        (flags.contains(.command) ? 256 : 0) | (flags.contains(.shift) ? 512 : 0)
            | (flags.contains(.option) ? 2048 : 0) | (flags.contains(.control) ? 4096 : 0)
            | (physicalFn ? Self.fnMask : 0)
    }
}

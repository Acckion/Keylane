import AppKit
import ApplicationServices
import Carbon
import KeylaneCore

/// Carbon cannot express Fn or physical modifier sides. Intercept only matching
/// configured chords, leaving all other input and marked synthetic input alone.
final class PhysicalShortcutEventTap {
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    // A press queued before a protected interval must not run after that interval.
    private(set) var inputGeneration: UInt64 = 0
    private var fnHeld = false
    private var pressed: [UInt32: UInt32] = [:]
    private var suppressedUntilUp: Set<UInt32> = []
    var match: ((Shortcut, Set<PhysicalModifier>) -> UInt32?)?
    var dispatch: ((UInt32, Bool) -> Void)?

    func start() -> Bool {
        if port != nil { return true }
        let mask = [CGEventType.flagsChanged, .keyDown, .keyUp].reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            return Unmanaged<PhysicalShortcutEventTap>.fromOpaque(context).takeUnretainedValue().route(type, event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
        let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return false }
        self.port = port; self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }

    private func route(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            inputGeneration &+= 1
            fnHeld = false
            releaseActive()
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        return routeKeyboardEvent(type, event, secureInput: IsSecureEventInputEnabled())
    }

    func routeKeyboardEvent(_ type: CGEventType, _ event: CGEvent, secureInput: Bool) -> Unmanaged<CGEvent>? {
        if secureInput {
            inputGeneration &+= 1
            fnHeld = false
            releaseActive()
            return Unmanaged.passUnretained(event)
        }
        guard !ModifierShortcuts.isUnmodifiedSyntheticEvent(event) else { return Unmanaged.passUnretained(event) }
        let key = UInt32(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        if type == .flagsChanged {
            if key == UInt32(PhysicalModifier.fn.rawValue) { fnHeld = event.flags.contains(.maskSecondaryFn) }
            return Unmanaged.passUnretained(event)
        }
        if type == .keyUp {
            if let id = pressed.removeValue(forKey: key) { dispatch?(id, true); return nil }
            return suppressedUntilUp.remove(key) != nil ? nil : Unmanaged.passUnretained(event)
        }
        guard type == .keyDown else { return Unmanaged.passUnretained(event) }
        if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
            return pressed[key] != nil || suppressedUntilUp.contains(key) ? nil : Unmanaged.passUnretained(event)
        }
        suppressedUntilUp.remove(key)
        let physicalFn = fnHeld || CGEventSource.keyState(.hidSystemState, key: PhysicalModifier.fn.rawValue)
        guard let native = NSEvent(cgEvent: event),
              let id = match?(Shortcut(event: native, physicalFn: physicalFn),
                              ModifierGestureMonitor.physicalModifiers(in: native)) else { return Unmanaged.passUnretained(event) }
        pressed[key] = id
        dispatch?(id, false)
        return nil
    }

    func releaseActive(_ release: ((UInt32) -> Void)? = nil) {
        let snapshot = pressed
        pressed.removeAll()
        suppressedUntilUp.formUnion(snapshot.keys)
        for id in snapshot.values {
            if let release { release(id) } else { dispatch?(id, true) }
        }
    }

    func stop() {
        releaseActive()
        suppressedUntilUp.removeAll(); fnHeld = false
        if let port { CFMachPortInvalidate(port) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        port = nil; source = nil
    }

    deinit { stop() }
}

import AppKit
import ApplicationServices
import Carbon
import KeylaneCore

/// Observes modifier gestures without swallowing or replaying keyboard input.
final class ModifierGestureMonitor {
    private var global: Any?
    private var local: Any?
    private var pending: DispatchWorkItem?
    private var tracker = ModifierShortcutTracker()
    private var ticket = UUID()
    private var enabled: Set<ModifierShortcutGesture> = []
    private var readsRawKeyboard = false
    var signal: ((ModifierShortcutTracker.Signal) -> Void)?

    func configure(_ gestures: Set<ModifierShortcutGesture>, readsRawKeyboard: Bool) {
        stop()
        guard !gestures.isEmpty, AXIsProcessTrusted() else { return }
        enabled = gestures
        self.readsRawKeyboard = readsRawKeyboard
        var mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if !readsRawKeyboard { mask.formUnion([.flagsChanged, .keyDown]) }
        global = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] in self?.observe($0) }
        local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.observe(event)
            return event
        }
    }

    func observeRawKeyboard(_ event: NSEvent) {
        guard readsRawKeyboard else { return }
        observe(event)
    }

    private func observe(_ event: NSEvent) {
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled() else { invalidate(); return }
        if let cgEvent = event.cgEvent, ModifierShortcuts.isUnmodifiedSyntheticEvent(cgEvent) { return }
        guard event.type == .flagsChanged, PhysicalModifier(rawValue: event.keyCode) != nil else {
            tracker.interrupt(); cancelTimer(); return
        }
        let held = Self.physicalModifiers(in: event)
        let signals = tracker.update(held: held, time: event.timestamp, enabled: enabled)
        signals.forEach { signal?($0) }
        scheduleDeadline()
    }

    private func scheduleDeadline() {
        cancelTimer()
        guard let deadline = tracker.nextDeadline else { return }
        let token = ticket
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.ticket == token else { return }
            self.pending = nil
            guard AXIsProcessTrusted(), !IsSecureEventInputEnabled() else {
                self.invalidate(); return
            }
            if let key = self.tracker.held.first,
               !CGEventSource.keyState(.hidSystemState, key: CGKeyCode(key.rawValue)) {
                return // A key-up may already be queued for this modifier.
            }
            self.tracker.tick(time: deadline).forEach { self.signal?($0) }
            self.scheduleDeadline()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline - ProcessInfo.processInfo.systemUptime), execute: work)
    }

    func interrupt() { tracker.interrupt(); cancelTimer() }

    static func physicalModifiers(in event: NSEvent) -> Set<PhysicalModifier> {
        let flags = event.modifierFlags
        // Side bits from the event snapshot (IOLLEvent.h). Query HID state only
        // if the keyboard omitted both side bits for a set aggregate flag.
        let pairs: [(NSEvent.ModifierFlags, PhysicalModifier, UInt, PhysicalModifier, UInt)] = [
            (.command, .leftCommand, 0x08, .rightCommand, 0x10),
            (.option, .leftOption, 0x20, .rightOption, 0x40),
            (.control, .leftControl, 0x01, .rightControl, 0x2000),
            (.shift, .leftShift, 0x02, .rightShift, 0x04),
        ]
        var held: Set<PhysicalModifier> = flags.contains(.function) ? [.fn] : []
        for (flag, left, leftBit, right, rightBit) in pairs where flags.contains(flag) {
            let mask = flags.rawValue & (leftBit | rightBit)
            if mask == 0 {
                for key in [left, right] where CGEventSource.keyState(.hidSystemState, key: CGKeyCode(key.rawValue)) {
                    held.insert(key)
                }
            } else {
                if mask & leftBit != 0 { held.insert(left) }
                if mask & rightBit != 0 { held.insert(right) }
            }
        }
        return held
    }

    private func cancelTimer() { ticket = UUID(); pending?.cancel(); pending = nil }
    func invalidate() {
        cancelTimer()
        let signals = tracker.reset()
        signals.forEach { signal?($0) }
    }
    func stop() {
        if let global { NSEvent.removeMonitor(global) }
        if let local { NSEvent.removeMonitor(local) }
        global = nil; local = nil
        enabled = []; readsRawKeyboard = false
        invalidate()
    }

    deinit { stop() }
}

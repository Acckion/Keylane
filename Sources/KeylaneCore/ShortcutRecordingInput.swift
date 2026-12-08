/// UI-only capture. Runtime shortcuts keep their own firing rules, while
/// recording waits for the whole modifier-only gesture to be released.
public struct ShortcutRecordingInput {
    public enum Phase: Equatable { case idle, capturing, locked }

    public private(set) var phase: Phase = .idle
    public private(set) var draft: Shortcut?
    public private(set) var held: Set<PhysicalModifier> = []
    public private(set) var singleDeadline: Double?
    private var tracker = ModifierShortcutTracker()
    private var candidate: ModifierShortcutGesture?
    private var ordinaryKeys: Set<UInt32> = []
    private var ordinaryStroke = false
    private var hasLocked = false

    public init(existing: Shortcut? = nil) {
        draft = existing
        if existing != nil {
            hasLocked = true
            phase = .locked
        }
    }

    public var liveKeycaps: [String] {
        held.isEmpty ? candidate?.keycaps ?? [] : ModifierShortcutGesture.chord(held).keycaps
    }

    public mutating func modifiersChanged(_ keys: Set<PhysicalModifier>, time: Double) {
        guard held != keys else { return }
        advance(time: time)
        held = keys
        if ordinaryStroke {
            tracker.interrupt()
            _ = tracker.update(held: keys, time: time, enabled: nil)
            endOrdinaryStrokeIfReleased()
            return
        }
        if !keys.isEmpty {
            if singleDeadline != nil { candidate = nil }
            singleDeadline = nil
            phase = .capturing
        }
        var signals: [ModifierShortcutTracker.Signal] = []
        if keys.isEmpty { signals += tracker.tick(time: time) }
        signals += tracker.update(held: keys, time: time, enabled: nil)
        for signal in signals {
            switch signal {
            case .pulse(let gesture), .press(let gesture): candidate = gesture
            case .release: break
            }
        }

        guard keys.isEmpty else { return }
        guard let candidate else { phase = hasLocked ? .locked : .idle; return }
        if candidate.kind == .chord && candidate.keys.count == 1 {
            singleDeadline = time + ModifierShortcutTracker.doubleTapWindow
        } else {
            lock(Shortcut(gesture: candidate))
        }
    }

    public mutating func ordinaryKeyDown(_ shortcut: Shortcut) {
        tracker.interrupt()
        ordinaryKeys.insert(shortcut.key)
        ordinaryStroke = true
        lock(shortcut)
    }

    public mutating func ordinaryKeyUp(_ key: UInt32) {
        ordinaryKeys.remove(key)
        endOrdinaryStrokeIfReleased()
    }

    private mutating func endOrdinaryStrokeIfReleased() {
        if ordinaryKeys.isEmpty && held.isEmpty { ordinaryStroke = false }
    }

    public mutating func advance(time: Double) {
        if let singleDeadline, time >= singleDeadline { completePendingSingle() }
    }

    /// Enter/Esc can confirm an already released single tap without waiting.
    public mutating func completePendingSingle() {
        guard singleDeadline != nil, let candidate else { return }
        lock(Shortcut(gesture: candidate))
    }

    public mutating func replace(_ shortcut: Shortcut?) {
        _ = tracker.reset()
        lock(shortcut)
    }

    private mutating func lock(_ shortcut: Shortcut?) {
        draft = shortcut
        candidate = nil
        singleDeadline = nil
        hasLocked = true
        phase = .locked
    }
}


// Shared keyboard disposition for the Launcher editor, before command actions
// can see the event. Settings recorders retain their existing key semantics.
public enum LauncherShortcutRecordingKey: Equatable {
    case cancel, confirm, clear, record, consumeRepeat

    public init(key: UInt16, hasModifiers: Bool, isRepeat: Bool) {
        if isRepeat { self = .consumeRepeat; return }
        guard !hasModifiers else { self = .record; return }
        switch key {
        case 53: self = .cancel
        case 36, 76: self = .confirm
        case 51, 117: self = .clear
        default: self = .record
        }
    }
}

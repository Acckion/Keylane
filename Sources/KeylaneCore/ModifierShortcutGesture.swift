public enum PhysicalModifier: UInt16, CaseIterable, Codable, Hashable {
    case rightCommand = 54, leftCommand = 55, leftShift = 56, leftOption = 58, leftControl = 59
    case rightShift = 60, rightOption = 61, rightControl = 62, fn = 63

    public var family: ShortcutModifierFamily? {
        switch self {
        case .leftCommand, .rightCommand: .command
        case .leftOption, .rightOption: .option
        case .leftControl, .rightControl: .control
        case .leftShift, .rightShift: .shift
        case .fn: nil
        }
    }

    public var keycap: String {
        switch self {
        case .leftCommand: "L⌘"; case .rightCommand: "R⌘"
        case .leftOption: "L⌥"; case .rightOption: "R⌥"
        case .leftControl: "L⌃"; case .rightControl: "R⌃"
        case .leftShift: "L⇧"; case .rightShift: "R⇧"
        case .fn: "Fn"
        }
    }
}

public struct ModifierShortcutGesture: Codable, Hashable {
    public enum Kind: String, Codable { case chord, doubleTap, hold }
    public let kind: Kind
    public let keys: Set<PhysicalModifier>
    public let eitherSide: Set<ShortcutModifierFamily>

    public init(kind: Kind, keys: Set<PhysicalModifier>, eitherSide: Set<ShortcutModifierFamily> = []) {
        self.kind = kind
        self.eitherSide = eitherSide
        // Use one canonical representative so cycling to “either” from either
        // physical side gives the same binding and serialized representation.
        var keys = keys
        for family in eitherSide where keys.contains(family.right) && !keys.contains(family.left) {
            keys.remove(family.right)
            keys.insert(family.left)
        }
        self.keys = keys
    }

    public var isValid: Bool {
        !keys.isEmpty && (kind == .chord || keys.count == 1)
            && eitherSide.allSatisfy { keys.contains($0.left) && !keys.contains($0.right) }
    }

    public func canCycleSide(of family: ShortcutModifierFamily) -> Bool {
        keys.contains(family.left) != keys.contains(family.right)
    }

    public func cyclingSide(of family: ShortcutModifierFamily) -> Self {
        guard canCycleSide(of: family) else { return self }
        var nextKeys = keys
        var nextEither = eitherSide
        let current: ShortcutModifierSide = eitherSide.contains(family) ? .either
            : keys.contains(family.left) ? .left : .right
        nextKeys.remove(family.left)
        nextKeys.remove(family.right)
        nextEither.remove(family)
        switch current.next {
        case .left: nextKeys.insert(family.left)
        case .right: nextKeys.insert(family.right)
        case .either: nextKeys.insert(family.left); nextEither.insert(family)
        }
        return .init(kind: kind, keys: nextKeys, eitherSide: nextEither)
    }

    /// Whether the two exact modifier sets can describe the same physical gesture.
    public func overlaps(_ other: Self) -> Bool {
        guard kind == other.kind, keys.count == other.keys.count,
              keys.contains(.fn) == other.keys.contains(.fn) else { return false }
        return ShortcutModifierFamily.allCases.allSatisfy { family in
            let ours = mask(for: family), theirs = other.mask(for: family)
            if ours == 0 || theirs == 0 || ours == 3 || theirs == 3 { return ours == theirs }
            return ours == theirs || eitherSide.contains(family) || other.eitherSide.contains(family)
        }
    }

    private func mask(for family: ShortcutModifierFamily) -> Int {
        (keys.contains(family.left) ? 1 : 0) | (keys.contains(family.right) ? 2 : 0)
    }

    public var keycaps: [String] {
        let caps = keys.sorted { $0.keycap < $1.keycap }.map { key in
            if let family = key.family, eitherSide.contains(family) { return family.symbol }
            return key.keycap
        }
        switch kind {
        case .chord: return caps
        case .doubleTap: return caps + caps
        case .hold: return ["长按"] + caps
        }
    }
    public var title: String { keycaps.joined(separator: " ") }

    public static func chord(_ keys: Set<PhysicalModifier>) -> Self { .init(kind: .chord, keys: keys) }
    public static func double(_ key: PhysicalModifier) -> Self { .init(kind: .doubleTap, keys: [key]) }
    public static func hold(_ key: PhysicalModifier) -> Self { .init(kind: .hold, keys: [key]) }

    public static let doubleLeftCommand = double(.leftCommand), doubleRightCommand = double(.rightCommand)
    public static let doubleLeftOption = double(.leftOption), doubleRightOption = double(.rightOption)
    public static let doubleLeftControl = double(.leftControl), doubleRightControl = double(.rightControl)
    public static let doubleLeftShift = double(.leftShift), doubleRightShift = double(.rightShift)
    public static let doubleFn = double(.fn), holdFn = hold(.fn)
    public static let bothCommand = chord([.leftCommand, .rightCommand]), bothOption = chord([.leftOption, .rightOption])
    public static let bothShift = chord([.leftShift, .rightShift]), bothControl = chord([.leftControl, .rightControl])

    public static let presets: [Self] = [.bothCommand, .bothOption, .bothControl, .bothShift]
        + PhysicalModifier.allCases.flatMap { key -> [Self] in [.chord([key]), .double(key), .hold(key)] }

    private enum CodingKeys: String, CodingKey { case kind, keys, eitherSide }
    public init(from decoder: Decoder) throws {
        if let raw = try? decoder.singleValueContainer().decode(String.self) {
            let legacy: [String: Self] = [
                "doubleCommand": .doubleLeftCommand, "doubleOption": .doubleLeftOption, "doubleControl": .doubleLeftControl,
                "doubleLeftCommand": .doubleLeftCommand, "doubleRightCommand": .doubleRightCommand,
                "doubleLeftOption": .doubleLeftOption, "doubleRightOption": .doubleRightOption,
                "doubleLeftControl": .doubleLeftControl, "doubleRightControl": .doubleRightControl,
                "doubleLeftShift": .doubleLeftShift, "doubleRightShift": .doubleRightShift, "doubleFn": .doubleFn,
                "bothCommand": .bothCommand, "bothOption": .bothOption, "bothShift": .bothShift, "holdFn": .holdFn,
            ]
            if let value = legacy[raw] { self = value; return }
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(kind: try container.decode(Kind.self, forKey: .kind),
                  keys: Set(try container.decode([PhysicalModifier].self, forKey: .keys)),
                  eitherSide: Set(try container.decodeIfPresent([ShortcutModifierFamily].self, forKey: .eitherSide) ?? []))
        guard isValid else { throw DecodingError.dataCorruptedError(forKey: .keys, in: container, debugDescription: "Invalid modifier gesture.") }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encode(keys.sorted { $0.rawValue < $1.rawValue }, forKey: .keys)
        if !eitherSide.isEmpty { try container.encode(eitherSide.sorted { $0.rawValue < $1.rawValue }, forKey: .eitherSide) }
    }
}

/// Collects the modifier set before producing a chord on its first release.
/// Normal keys invalidate a candidate before it can compete with their shortcut.
public struct ModifierShortcutTracker {
    public enum Signal: Equatable {
        case pulse(ModifierShortcutGesture), press(ModifierShortcutGesture), release(ModifierShortcutGesture)
    }
    public static let holdDelay: Double = 0.3
    public static let doubleTapWindow: Double = 0.35
    public private(set) var held: Set<PhysicalModifier> = []
    private var candidate: Set<PhysicalModifier> = []
    private var blocked = false
    private var soloStarted: Double?
    private var hold: (key: PhysicalModifier, time: Double)?
    private var previousTap: (key: PhysicalModifier, time: Double, pendingSingle: Bool)?
    private var active: ModifierShortcutGesture?
    public var nextDeadline: Double? {
        if let hold { return hold.time }
        if held.isEmpty, let tap = previousTap, tap.pendingSingle { return tap.time + Self.doubleTapWindow }
        return nil
    }
    public init() {}

    // nil is the recording mode, which recognizes any supported gesture.
    public mutating func update(held keys: Set<PhysicalModifier>, time: Double, enabled: Set<ModifierShortcutGesture>?) -> [Signal] {
        guard held != keys else { return [] }
        let old = held
        var signals: [Signal] = []
        if old.isEmpty { signals += tick(time: time) }
        held = keys
        func enables(_ gesture: ModifierShortcutGesture) -> Bool { enabled?.contains { $0.overlaps(gesture) } ?? true }

        if let active {
            if !keys.isSuperset(of: active.keys) { self.active = nil; signals.append(.release(active)) }
            if keys.isEmpty { blocked = false }
            return signals
        }
        if blocked {
            if keys.isEmpty { blocked = false }
            return signals
        }

        if keys.isStrictSuperset(of: old) {
            candidate = keys
            if keys.count == 1, let key = keys.first {
                if let tap = previousTap, tap.key != key { signals += flushTap() }
                soloStarted = time
                hold = enables(.hold(key)) ? (key, time + Self.holdDelay) : nil
            } else {
                soloStarted = nil
                hold = nil
                signals += flushTap()
            }
            return signals
        }

        hold = nil
        let started = soloStarted
        soloStarted = nil
        let chord = ModifierShortcutGesture.chord(candidate)
        candidate = []
        blocked = !keys.isEmpty
        guard chord.isValid, keys.isSubset(of: old) else { return signals }
        guard chord.keys.count == 1, let key = chord.keys.first else {
            if enables(chord) { signals.append(.pulse(chord)) }
            return signals
        }
        let double = ModifierShortcutGesture.double(key)
        if enables(double), let tap = previousTap, tap.key == key, let started,
           (0...Self.doubleTapWindow).contains(started - tap.time),
           (0...Self.holdDelay).contains(time - started) {
            previousTap = nil
            signals.append(.pulse(double))
        } else {
            signals += flushTap()
            if enables(double), let started, (0...Self.holdDelay).contains(time - started) {
                previousTap = (key, time, enabled != nil && enables(chord))
                if enabled == nil { signals.append(.pulse(chord)) }
            } else if enables(chord) { signals.append(.pulse(chord)) }
        }
        return signals
    }

    public mutating func interrupt() {
        // A pending single tap that is followed by a normal key is discarded,
        // so the modifier remains usable as part of an ordinary shortcut.
        candidate = []; previousTap = nil; hold = nil; soloStarted = nil
        if !held.isEmpty { blocked = true }
    }

    private mutating func flushTap() -> [Signal] {
        defer { previousTap = nil }
        guard let tap = previousTap, tap.pendingSingle else { return [] }
        return [.pulse(.chord([tap.key]))]
    }

    public mutating func tick(time: Double) -> [Signal] {
        if let hold, time >= hold.time, held == [hold.key], !blocked {
            let fired = ModifierShortcutGesture.hold(hold.key)
            interrupt()
            active = fired
            return [.press(fired)]
        }
        if let tap = previousTap, held.isEmpty, time >= tap.time + Self.doubleTapWindow { return flushTap() }
        return []
    }

    public mutating func reset() -> [Signal] {
        let release: [Signal] = active.map { [.release($0)] } ?? []
        self = Self()
        return release
    }
}

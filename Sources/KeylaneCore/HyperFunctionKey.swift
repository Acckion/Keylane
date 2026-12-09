public enum HyperKeySource: String, CaseIterable {
    case capsLock
    case f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12

    public static let available = Array(allCases.dropFirst())

    public var title: String {
        self == .capsLock ? "Caps Lock（暂不可用）" : rawValue.uppercased()
    }

    /// macOS ANSI virtual key codes, independent of the active keyboard layout.
    public var keyCode: UInt16? {
        switch self {
        case .capsLock: nil
        case .f1: 122; case .f2: 120; case .f3: 99; case .f4: 118
        case .f5: 96; case .f6: 97; case .f7: 98; case .f8: 100
        case .f9: 101; case .f10: 109; case .f11: 103; case .f12: 111
        }
    }
}

/// A function key is deferred until release so a Hyper chord never also
/// delivers the original F-key action. Each translated key owns its release.
public struct HyperFunctionKeyTracker {
    public enum SourceRelease: Equatable { case passThrough, replay, suppress }
    public enum Mapping: Equatable { case hyper, hyperWithoutFn }

    private var held: Mapping?
    private var usedInChord = false
    private var chords: [UInt16: Mapping] = [:]

    public init() {}

    public mutating func beginSource(viaFn: Bool) {
        held = viaFn ? .hyperWithoutFn : .hyper
        usedInChord = false
    }

    public mutating func releaseSource() -> SourceRelease {
        guard held != nil else { return .passThrough }
        held = nil
        return usedInChord ? .suppress : .replay
    }

    public mutating func keyDown(_ key: UInt16, isRepeat: Bool) -> Mapping? {
        if isRepeat { return chords[key] }
        chords[key] = held
        if held != nil { usedInChord = true }
        return held
    }

    public mutating func keyUp(_ key: UInt16) -> Mapping? {
        chords.removeValue(forKey: key)
    }
}

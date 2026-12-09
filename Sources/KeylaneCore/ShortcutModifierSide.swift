public enum ShortcutModifierSide: String, Codable, Hashable {
    case left, right, either

    public var next: Self {
        switch self { case .either: .left; case .left: .right; case .right: .either }
    }

    public func overlaps(_ other: Self) -> Bool { self == .either || other == .either || self == other }
}

public enum ShortcutModifierFamily: UInt32, Codable, CaseIterable, Hashable {
    case control = 4096, option = 2048, shift = 512, command = 256

    public var symbol: String {
        switch self { case .control: "⌃"; case .option: "⌥"; case .shift: "⇧"; case .command: "⌘" }
    }

    public var left: PhysicalModifier {
        switch self { case .control: .leftControl; case .option: .leftOption; case .shift: .leftShift; case .command: .leftCommand }
    }

    public var right: PhysicalModifier {
        switch self { case .control: .rightControl; case .option: .rightOption; case .shift: .rightShift; case .command: .rightCommand }
    }

    public func keycap(side: ShortcutModifierSide) -> String {
        switch side { case .left: "L" + symbol; case .right: "R" + symbol; case .either: symbol }
    }

    public func canDistinguish(in held: Set<PhysicalModifier>, side: ShortcutModifierSide) -> Bool {
        switch side {
        case .either: true
        case .left: held.contains(left) && !held.contains(right)
        case .right: held.contains(right) && !held.contains(left)
        }
    }
}

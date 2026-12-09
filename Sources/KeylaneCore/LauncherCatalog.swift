import Foundation

public struct CatalogApplication: Identifiable {
    public let url: URL
    public let identity: ApplicationIdentity
    public var id: String { url.path }
}
public enum ApplicationCatalog {
    public static var defaultRoots: [String] { ["/Applications", "/System/Applications", "/System/Library/CoreServices/Applications", "/System/Cryptexes/App/System/Applications", NSHomeDirectory() + "/Applications"] }
    public static func scan(roots: [String], excluded: Set<String>, languages: [String] = Locale.preferredLanguages,
                            customDepth: Int? = nil,
                            isCancelled: () -> Bool = { false }) -> [CatalogApplication] {
        var found: [String:CatalogApplication] = [:]
        for root in roots {
            guard !isCancelled() else { return [] }
            let rootURL = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
            let depth = defaultRoots.contains(root) ? nil : customDepth
            guard let iterator = FileManager.default.enumerator(at: rootURL, includingPropertiesForKeys: [.isAliasFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            while let url = iterator.nextObject() as? URL {
                guard !isCancelled() else { return [] }
                if let depth, iterator.level >= depth { iterator.skipDescendants() }
                let target: URL
                if (try? url.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile) == true {
                    guard let resolved = try? URL(resolvingAliasFileAt: url, options: [.withoutUI, .withoutMounting]) else { continue }
                    target = resolved
                } else {
                    target = url
                }
                guard target.pathExtension.lowercased() == "app" else { continue }
                iterator.skipDescendants()
                let canonical = target.resolvingSymlinksInPath().standardizedFileURL
                guard !excluded.contains(url.path), !excluded.contains(canonical.path), found[canonical.path] == nil,
                      let info = installedInfo(canonical) else { continue }
                let identity = ApplicationIdentity(url: canonical, preferredLanguages: languages, installedInfo: info)
                found[canonical.path] = CatalogApplication(url: canonical, identity: identity)
            }
        }
        return found.values.sorted {
            let comparison = $0.identity.displayName.localizedStandardCompare($1.identity.displayName)
            return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
        }
    }

    /// An installer can create the .app directory long before publishing Info.plist.
    /// Do not let a process-cached Bundle stand in for the current installation.
    private static func installedInfo(_ bundle: URL) -> [String: Any]? {
        for relative in ["Contents/Info.plist", "Info.plist"] {
            let infoURL = bundle.appendingPathComponent(relative)
            guard let values = try? infoURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, let size = values.fileSize, (1...2_097_152).contains(size),
                  let data = try? Data(contentsOf: infoURL), data.count <= 2_097_152,
                  let info = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
                  let id = info["CFBundleIdentifier"] as? String, !id.isEmpty else { continue }
            return info
        }
        return nil
    }

}
public struct Shortcut: Codable, Equatable, Hashable {
    public var key: UInt32
    public var modifiers: UInt32 {
        didSet {
            if let modifierSides {
                let remaining = modifierSides.filter { modifiers & $0.key.rawValue != 0 }
                self.modifierSides = remaining.isEmpty ? nil : remaining
            }
        }
    }
    public private(set) var modifierSides: [ShortcutModifierFamily: ShortcutModifierSide]?
    public private(set) var gesture: ModifierShortcutGesture?
    public init(key: UInt32, modifiers: UInt32) { self.key = key; self.modifiers = modifiers }
    public init(gesture: ModifierShortcutGesture) { key = 0; modifiers = 0; self.gesture = gesture }
    public static let fnMask: UInt32 = 1 << 16
    public static let extendedFunctionKeys: Set<UInt32> = [105, 107, 113, 106, 64, 79]
    public var usesFn: Bool { gesture == nil && modifiers & Self.fnMask != 0 }
    public var needsPhysicalChordMonitor: Bool { gesture == nil && (usesFn || modifierSides != nil) }
    public var needsEventMonitor: Bool { gesture != nil || needsPhysicalChordMonitor }

    public func canCycleSide(of family: ShortcutModifierFamily) -> Bool {
        if let gesture { return gesture.canCycleSide(of: family) }
        return modifiers & family.rawValue != 0
    }

    public func cyclingSide(of family: ShortcutModifierFamily) -> Self {
        if let gesture { return .init(gesture: gesture.cyclingSide(of: family)) }
        guard canCycleSide(of: family) else { return self }
        var next = self
        var sides = modifierSides ?? [:]
        let side = (sides[family] ?? .either).next
        sides[family] = side == .either ? nil : side
        next.modifierSides = sides.isEmpty ? nil : sides
        return next
    }

    public func overlaps(_ other: Self) -> Bool {
        if let gesture, let theirs = other.gesture { return gesture.overlaps(theirs) }
        guard gesture == nil, other.gesture == nil, key == other.key, modifiers == other.modifiers else { return false }
        return ShortcutModifierFamily.allCases.allSatisfy {
            (modifierSides?[$0] ?? .either).overlaps(other.modifierSides?[$0] ?? .either)
        }
    }

    public func matchesPhysicalChord(_ recorded: Self, held: Set<PhysicalModifier>) -> Bool {
        guard recorded.gesture == nil, overlaps(recorded) else { return false }
        return modifierSides?.allSatisfy { family, side in family.canDistinguish(in: held, side: side) } ?? true
    }

    public var isValid: Bool {
        if let gesture { return gesture.isValid && key == 0 && modifiers == 0 && modifierSides == nil }
        let allowed = UInt32(256 | 512 | 2048 | 4096) | Self.fnMask
        guard key < 128, modifiers & ~allowed == 0 else { return false }
        if let modifierSides, modifierSides.isEmpty || !modifierSides.allSatisfy({ modifiers & $0.key.rawValue != 0 && $0.value != .either }) { return false }
        return modifiers & (UInt32(256 | 2048 | 4096) | Self.fnMask) != 0
            || modifiers == 0 && Self.extendedFunctionKeys.contains(key)
    }
    public static let launcher = Shortcut(key: 49, modifiers: 2048)
}
public enum ShortcutValidation {
    /// The old launcher preference can fill an empty or default binding, but
    /// never displaces a custom launcher shortcut or another command.
    public static func migratingLauncherDoubleTap(_ legacy: String, in bindings: [String: Shortcut]) -> [String: Shortcut]? {
        guard bindings["launcher"] == nil || bindings["launcher"] == .launcher else { return nil }
        let gesture: ModifierShortcutGesture
        switch legacy {
        case "command": gesture = .doubleLeftCommand
        case "option": gesture = .doubleLeftOption
        case "control": gesture = .doubleLeftControl
        case "shift": gesture = .doubleLeftShift
        default: return nil
        }
        let shortcut = Shortcut(gesture: gesture)
        guard !bindings.contains(where: { $0.key != "launcher" && $0.value.overlaps(shortcut) }) else { return nil }
        var result = bindings
        result["launcher"] = shortcut
        return result
    }

    public static func conflict(in bindings: [String:Shortcut]) -> String? {
        var seen: [Shortcut:String] = [:]
        for id in bindings.keys.sorted() {
            guard let shortcut = bindings[id], shortcut.isValid else { return "请选择受支持的修饰键手势、组合键或 F13–F18。" }
            if shortcut.modifierSides == nil && shortcut.modifiers == 256 && Set<UInt32>([0,4,6,7,8,9,12,18,19,20,21,22,23,25,26,28,40,43]).contains(shortcut.key) { return "该快捷键保留给文本编辑或窗口内操作。" }
            if let other = seen.first(where: { $0.key.overlaps(shortcut) })?.value { return "快捷键冲突：\(other) 与 \(id)" }
            seen[shortcut] = id
        }
        return nil
    }
}
public struct ModifierTapTracker {
    private var pressedAt: Double?
    private var releasedAt: Double?
    public init() {}
    public mutating func cancel() { pressedAt = nil; releasedAt = nil }
    public mutating func update(pressed: Bool, time: Double) -> Bool {
        if pressed { pressedAt = time; return false }
        guard let start = pressedAt, time - start <= 0.25 else { cancel(); return false }
        pressedAt = nil
        if let last = releasedAt, time - last <= 0.35 { releasedAt = nil; return true }
        releasedAt = time; return false
    }
}
public struct SearchResultRank {
    public var score: Int
    public var favorite: Bool
    public var uses: Int
    public var title: String
    public var id: String
    private let priority: Int
    private let relevanceBand: Int
    private let queryUsage: Double
    private let overallUsage: Double

    public init(score: Int, favorite: Bool, uses: Int, title: String, id: String,
                priority: Int = 0, relevanceBand: Int? = nil, queryUsage: Double = 0, overallUsage: Double = 0) {
        self.score = score
        self.favorite = favorite
        self.uses = uses
        self.title = title
        self.id = id
        self.priority = priority
        self.relevanceBand = relevanceBand ?? score
        self.queryUsage = queryUsage
        self.overallUsage = overallUsage
    }

    public func precedes(_ other: SearchResultRank) -> Bool {
        if priority != other.priority { return priority > other.priority }
        if relevanceBand != other.relevanceBand { return relevanceBand > other.relevanceBand }
        if favorite != other.favorite { return favorite }
        if queryUsage != other.queryUsage { return queryUsage > other.queryUsage }
        if overallUsage != other.overallUsage { return overallUsage > other.overallUsage }
        if score != other.score { return score > other.score }
        if uses != other.uses { return uses > other.uses }
        let result = title.localizedStandardCompare(other.title)
        return result == .orderedSame ? id < other.id : result == .orderedAscending
    }
}
public enum ArgumentParser {
    public enum Failure: Error { case unfinishedQuote }
    public static func parse(_ text: String) throws -> [String] {
        var arguments: [String] = []; var value = ""; var quote: Character?; var escaped = false; var started = false
        for char in text {
            if escaped { value.append(char); escaped = false; started = true; continue }
            if char == "\\" && quote != "'" { escaped = true; started = true; continue }
            if let active = quote { if char == active { quote = nil } else { value.append(char) }; continue }
            if char == "\"" || char == "'" { quote = char; started = true }
            else if char.isWhitespace { if started { arguments.append(value); value = ""; started = false } }
            else { value.append(char); started = true }
        }
        guard quote == nil && !escaped else { throw Failure.unfinishedQuote }
        if started { arguments.append(value) }; return arguments
    }
}

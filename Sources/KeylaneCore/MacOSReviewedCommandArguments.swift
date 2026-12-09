import Foundation

/// Ordered host input contract shared by menu, search, hotkeys and deep links.
struct MacOSReviewedCommandArguments: Sendable {
    let names: [String]
    let requiredCount: Int

    var count: ClosedRange<Int> { requiredCount...names.count }

    func ordered(_ values: [String: String]) -> [String]? {
        guard count.contains(values.count),
              Set(values.keys) == Set(names.prefix(values.count)),
              values.values.allSatisfy({
                  !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                      $0.utf8.count <= 256 && !$0.utf8.contains(0)
              }) else { return nil }
        return names.prefix(values.count).compactMap { values[$0] }
    }

    func named(_ values: [String]) -> [String: String]? {
        guard count.contains(values.count) else { return nil }
        let result = Dictionary(uniqueKeysWithValues: zip(names, values))
        return ordered(result) == nil ? nil : result
    }
}

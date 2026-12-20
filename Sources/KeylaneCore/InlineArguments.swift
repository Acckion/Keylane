import Foundation

package struct InlineArgument: Equatable {
    package struct Choice: Equatable {
        package let title: String
        package let value: String
        package init(_ title: String, _ value: String) {
            self.title = title
            self.value = value
        }
    }

    package let title: String
    package let required: Bool
    package let initial: String
    package let choices: [Choice]
    package let secure: Bool

    package init(_ title: String, required: Bool = true, initial: String = "",
                 choices: [Choice] = [], secure: Bool = false) {
        self.title = title
        self.required = required
        self.initial = initial
        self.choices = choices
        self.secure = secure
    }

    package init(_ argument: DynamicTemplate.Argument) {
        self.init(argument.title, required: argument.defaultValue == nil, initial: argument.defaultValue ?? "",
                  choices: argument.options.map { Choice($0, $0) })
    }

    // Keep short fields at intrinsic width and share the remainder among long ones.
    package static func widths(_ preferred: [CGFloat], available: CGFloat, spacing: CGFloat = 7) -> [CGFloat] {
        var result = preferred
        var budget = max(0, available - CGFloat(max(0, preferred.count - 1)) * spacing)
        for (offset, index) in preferred.indices.sorted(by: { preferred[$0] < preferred[$1] }).enumerated() {
            let width = min(preferred[index], floor(budget / CGFloat(preferred.count - offset)))
            result[index] = width
            budget -= width
        }
        return result
    }

    package static func render(_ plan: DynamicTemplate.Plan, values: [String],
                               deliver: (DynamicTemplate.Rendered) -> Bool) throws -> Bool {
        guard let named = named(plan.arguments, values) else { return false }
        return try deliver(plan.resolve(named))
    }

    // -1 is the command query. Only Tab wraps beyond the final field.
    package static func destination(from index: Int, count: Int, left: Bool, tab: Bool) -> Int? {
        guard (0..<count).contains(index) else { return nil }
        if left { return index - 1 }
        if index + 1 < count { return index + 1 }
        return tab ? -1 : nil
    }

    package func accepts(_ value: String) -> Bool {
        if value.isEmpty { return !required }
        return choices.isEmpty || choices.contains { $0.value == value }
    }

    package static func named(_ fields: [DynamicTemplate.Argument], _ values: [String]) -> [String: String]? {
        guard fields.count == values.count,
              zip(fields, values).allSatisfy({ InlineArgument($0).accepts($1) }) else { return nil }
        return Dictionary(uniqueKeysWithValues: zip(fields.map(\.id), values))
    }
}

/// Each submission owns one completion. Cancellation replaces the draft and
/// invalidates pending callbacks, even if the same command is reopened.
package struct InlineArgumentDraft {
    package var values: [String]
    package private(set) var pending: UUID?

    package init(values: [String] = []) { self.values = values }

    package mutating func begin() -> UUID? {
        guard pending == nil, !values.isEmpty else { return nil }
        let token = UUID()
        pending = token
        return token
    }

    package mutating func finish(_ token: UUID, success: Bool) -> Bool {
        guard pending == token else { return false }
        pending = nil
        if success { values = [] }
        return true
    }
}

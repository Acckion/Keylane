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

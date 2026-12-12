import Foundation

/// Bounded pending dropdown input; caller owns scheduling and page lifetime.
package struct DropdownSearchQueue: Sendable {
    package static let limit = 64
    private var values: [String] = []
    private var delayed = false
    package init() {}
    package var firstReady: String? { delayed ? nil : values.first }
    package mutating func enqueue(_ value: String, throttled: Bool) -> Bool {
        if throttled { values = [value]; delayed = true; return true }
        guard values.count < Self.limit else {
            values[values.count - 1] = value
            return false
        }
        values.append(value); delayed = false; return true
    }
    package mutating func release() { delayed = false }
    package mutating func removeFirst() { if !values.isEmpty { values.removeFirst() } }
    package mutating func clear() { values.removeAll(); delayed = false }
}

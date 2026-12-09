import Foundation

/// Coalesce overlapping OS lookups without losing a pending startup/wake recovery.
public struct FocusFilterRefreshState: Sendable {
    private var generation = 0
    public private(set) var recovering = false
    public init() {}
    public mutating func begin(recovering: Bool) -> Int {
        generation += 1; self.recovering = self.recovering || recovering
        return generation
    }
    public func isCurrent(_ ticket: Int) -> Bool { ticket == generation }
    public mutating func complete(_ ticket: Int) { if isCurrent(ticket) { recovering = false } }
    public mutating func reset() { generation += 1; recovering = false }
}

/// Cancelling a Swift task does not guarantee an App Intents lookup has
/// returned. Hold the slot until it actually exits, including across detach.
public struct FocusFilterLookupGate: Sendable {
    public enum Trigger: String, Sendable {
        case activation, permissionRestored, recovery
    }
    public enum Admission: Equatable { case start, queued, ignored }
    private var inFlight = false
    private var pending: Trigger?
    private var lastAttempt: TimeInterval?
    public init() {}

    public mutating func request(_ trigger: Trigger, at now: TimeInterval) -> Admission {
        if inFlight {
            guard trigger != .activation else { return .ignored }
            if pending != .recovery { pending = trigger }
            return .queued
        }
        if trigger == .activation, let lastAttempt, now - lastAttempt < 30 { return .ignored }
        inFlight = true; lastAttempt = now
        return .start
    }

    public mutating func finish() -> Trigger? {
        inFlight = false
        defer { pending = nil }
        return pending
    }

    /// A system push supersedes pending reads. It is never itself throttled.
    public mutating func receivedDelivery(at now: TimeInterval) {
        pending = nil
        lastAttempt = now
    }

    public mutating func invalidate() {
        pending = nil
        lastAttempt = nil
    }
}

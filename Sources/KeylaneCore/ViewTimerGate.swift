import Foundation

// Host-only candidate. Created per view invocation, never shared with React's
// scheduler. Call on the supervisor thread after ticket and revision checks.
struct ViewTimerGate {
    struct Timer: Equatable {
        let id: UInt32
        let deadline: UInt64
        let eligibleAt: UInt64
    }
    enum Failure: Error { case disabled, invalid, exhausted }
    private let enabled: Bool
    private let now: () -> UInt64
    private var timers: [UInt32: Timer] = [:]
    private var issued = 0
    private let maxTimers = 32
    private let maxDeliveries = 96
    // A minimum period prevents zero-delay guest loops consuming all frames.
    private let minDelay: UInt64 = 10_000_000
    private let maxDelay: UInt64 = 60_000_000_000
    init(enabled: Bool = false, now: @escaping () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }) {
        self.enabled = enabled; self.now = now
    }
    mutating func schedule(id: UInt32, delayNanoseconds delay: UInt64) throws {
        guard enabled else { throw Failure.disabled }
        guard id > 0, delay <= maxDelay, timers[id] == nil, timers.count < maxTimers else { throw Failure.invalid }
        guard issued < maxDeliveries else { throw Failure.exhausted }
        let time = now(), bounded = max(delay, minDelay)
        guard time <= UInt64.max - bounded else { throw Failure.invalid }
        timers[id] = Timer(id: id, deadline: time + delay, eligibleAt: time + bounded)
    }
    mutating func cancel(id: UInt32) { timers.removeValue(forKey: id) }
    mutating func retire() { timers.removeAll(); issued = maxDeliveries }
    mutating func peekDue(isCurrent: Bool, canAdvance: Bool, hostBusy: Bool) throws -> Timer? {
        guard isCurrent else { retire(); return nil }
        guard enabled, canAdvance, !hostBusy else { return nil }
        // A scan crossing a deadline must not skip an earlier immediate.
        // Preserve requested order for short timers even when the safety floor
        // makes them eligible together. A later immediate can precede a timeout.
        let cutoff = now()
        guard let candidate = timers.values.filter({ $0.eligibleAt <= cutoff }).min(by: {
            ($0.deadline, $0.id) < ($1.deadline, $1.id)
        }) else { return nil }
        guard issued < maxDeliveries else { timers.removeAll(); throw Failure.exhausted }
        return candidate
    }
    mutating func consume(_ candidate: Timer) -> Bool {
        guard timers[candidate.id] == candidate, issued < maxDeliveries else { return false }
        timers.removeValue(forKey: candidate.id); issued += 1; return true
    }
    var pendingCount: Int { timers.count }
}

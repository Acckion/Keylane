import Foundation

/// The selector records prior consent. Pausing never overwrites it or another profile.
package struct ExtensionRuntimePreference {
    private let defaults: UserDefaults
    private let selector: String
    package init(defaults: UserDefaults, selector: String) {
        self.defaults = defaults
        self.selector = selector
    }
    package var paused: Bool { defaults.bool(forKey: selector + ".paused") }
    package var shouldConnect: Bool { !paused && defaults.string(forKey: selector) != nil }
    package enum Connection: Equatable {
        case idle, enroll, reopen(UUID), invalid
    }

    package func connection(confirmed: Bool, replacing: Bool = false) -> Connection {
        guard confirmed || shouldConnect else { return .idle }
        if replacing { return confirmed ? .enroll : .idle }
        guard let stored = defaults.object(forKey: selector) else { return confirmed ? .enroll : .idle }
        guard let text = stored as? String, let id = UUID(uuidString: text) else { return .invalid }
        return .reopen(id)
    }

    package func setPaused(_ value: Bool) { defaults.set(value, forKey: selector + ".paused") }
}

/// One value per admitted periodic command. No permission or manifest decisions here.
package struct ExtensionRefreshSchedule: Sendable {
    package enum Kind: Sendable { case menuBar, noView }

    // A direct invocation preempts polling. Forwarded work can wait for
    // its source to unwind but must never cancel another invocation.
    package enum BusyAction { case preempt, enqueue, ignore }
    package static func busyAction(input: MacOSReviewedCommandLifecycle.Input,
                                   polling: Bool, queued: Bool) -> BusyAction {
        if queued { return .ignore }
        if input.forwarded { return .enqueue }
        return polling && input.type == .userInitiated ? .preempt : .ignore
    }

    package struct MenuRefresh {
        private var pending: MacOSReviewedCommandLifecycle.Input?
        package init() {}
        package mutating func request(_ input: MacOSReviewedCommandLifecycle.Input) {
            if input.type == .userInitiated && !input.forwarded { pending = input }
        }
        package mutating func take() -> MacOSReviewedCommandLifecycle.Input? {
            defer { pending = nil }
            return pending
        }
    }

    private static let limit = 86_400
    private let base: Int
    private let phase: Int
    private var retry: Int

    package init?(kind: Kind, commandID: String, intervalSeconds: Int?) {
        guard let seconds = intervalSeconds, seconds >= 10 else { return nil }
        base = max(kind == .menuBar ? 10 : 60, seconds)
        retry = base

        // FNV-1a on UTF-8 avoids randomized per-process Hasher seeds.
        let key = commandID.utf8.reduce(UInt64(14695981039346656037)) {
            ($0 ^ UInt64($1)) &* 1099511628211
        }
        phase = Int(key % UInt64(min(300, base / 10)))
    }

    package var delaySeconds: Int { base >= Self.limit ? base : min(Self.limit, retry + phase) }

    /// Only record completed attempts. Skipped ticks and cancellation leave the delay unchanged.
    package mutating func record(success: Bool) {
        guard base < Self.limit else { return }
        retry = success ? base : min(Self.limit, retry * 2)
    }
}

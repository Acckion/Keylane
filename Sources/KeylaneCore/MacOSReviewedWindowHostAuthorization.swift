import Foundation
import os

/// Mirrors the native module lifecycle into a lease which is safe to consult
/// on the AX queue. Re-enabling never revives an already-issued request.
package final class MacOSReviewedWindowHostAuthorization: Sendable {
    private let current = OSAllocatedUnfairLock<UUID?>(initialState: nil)

    package init() {}

    package func setEnabled(_ enabled: Bool) {
        current.withLock { active in
            if !enabled { active = nil }
            else if active == nil { active = UUID() }
        }
    }

    package func lease() -> (@Sendable () -> Bool)? {
        guard let expected = current.withLock({ $0 }) else { return nil }
        return { [self] in current.withLock { $0 == expected } }
    }
}

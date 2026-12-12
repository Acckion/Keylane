/// One value per admitted periodic command. No permission or manifest decisions here.
package struct ExtensionRefreshSchedule: Sendable {
    package enum Kind: Sendable { case menuBar, noView }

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

import Foundation

/// A utility QoS alone does not limit how often another database batch starts.
/// Pace only deferred body reads, not filename updates or live searches.
public enum FileContentPacing {
    public static func delay(batchSeconds: TimeInterval, foreground: Bool, lowPower: Bool) -> TimeInterval {
        let work = batchSeconds.isFinite ? max(0, batchSeconds) : 0
        if lowPower { return max(0.5, work * 5) }
        if foreground { return max(0.075, work) }
        return max(0.25, work * 3)
    }
}

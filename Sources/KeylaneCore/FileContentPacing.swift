import Foundation

/// A utility QoS alone does not limit how often another database batch starts.
/// Pace only deferred body reads, not filename updates or live searches.
public enum FileContentPacing {
    public static let readLimit = 8
    public static let commitLimit = 32
    public static let softBodyByteLimit = 512 * 1024
    public static let softReadSeconds = 0.15

    public static func batchLimit(foreground: Bool, lowPower: Bool) -> Int {
        foreground || lowPower ? readLimit : commitLimit
    }

    public static func delay(batchSeconds: TimeInterval, foreground: Bool, lowPower: Bool, jobs: Int = 1) -> TimeInterval {
        // A larger commit should not multiply the minimum background read rate.
        let slices = Double(max(1, (jobs + readLimit - 1) / readLimit))
        let work = batchSeconds.isFinite ? max(0, batchSeconds) : 0
        if lowPower { return max(0.5 * slices, work * 5) }
        if foreground { return max(0.075 * slices, work) }
        return max(0.25 * slices, work * 3)
    }
}

import Foundation

/// The display callback samples this timeline from elapsed time, not from
/// the number of callbacks. A late frame does not stretch the transition.
public struct LauncherResizeTimeline {
    public struct Frame: Equatable {
        public let merge: CGFloat
        public let resize: CGFloat?
        public let complete: Bool
    }

    private let initialMerge: CGFloat
    private let mergeDuration: TimeInterval
    private let resizeDuration: TimeInterval

    public init(expands: Bool, startsAtCompactHeight: Bool, initialMerge: CGFloat) {
        self.initialMerge = initialMerge
        mergeDuration = expands && startsAtCompactHeight ? 0.16 * (1 - initialMerge) : 0
        resizeDuration = expands ? 0.34 : 0.23
    }

    public func frame(at elapsed: TimeInterval, endsCompact: Bool) -> Frame {
        let elapsed = max(0, elapsed)
        if elapsed < mergeDuration {
            return .init(merge: initialMerge + (1 - initialMerge) * (elapsed / mergeDuration),
                         resize: nil, complete: false)
        }
        let progress = min(1, (elapsed - mergeDuration) / resizeDuration)
        return .init(merge: progress == 1 && endsCompact ? 0 : 1,
                     resize: progress * progress * (3 - 2 * progress), complete: progress == 1)
    }
}

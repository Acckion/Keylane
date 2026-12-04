import Foundation
import Observation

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

/// Structural consumers observe the thresholds, not the per-frame animation values.
@Observable
package final class LauncherResizePresentation {
    package private(set) var height: CGFloat
    package private(set) var merge: CGFloat
    package private(set) var isCompactSurface: Bool
    package private(set) var showsFooter: Bool
    private let compactHeight: CGFloat
    private let footerHeight: CGFloat

    package init(height: CGFloat, compactHeight: CGFloat, footerHeight: CGFloat) {
        self.compactHeight = compactHeight
        self.footerHeight = footerHeight
        self.height = height
        merge = 1
        isCompactSurface = height <= compactHeight + 0.5
        showsFooter = height >= footerHeight
    }

    package func update(height: CGFloat, merge: CGFloat) {
        if self.height != height {
            self.height = height
            let compact = height <= compactHeight + 0.5
            let footer = height >= footerHeight
            if isCompactSurface != compact { isCompactSurface = compact }
            if showsFooter != footer { showsFooter = footer }
        }
        if self.merge != merge { self.merge = merge }
    }
}

/// These are the logical inputs that determine size, before backing-pixel rounding.
/// Search text and page identity are deliberately excluded when they do not change size.
package struct LauncherResizeIntent: Equatable {
    package let compact: Bool
    package let scale: CGFloat

    package init(compact: Bool, scale: CGFloat) {
        self.compact = compact
        self.scale = scale
    }

    package enum Disposition: Equatable {
        case proceed
        case superseded
        case retarget
    }

    package func disposition(latest: Self, ownsCallback: Bool) -> Disposition {
        guard ownsCallback else { return .superseded }
        return self == latest ? .proceed : .retarget
    }
}

import Foundation

/// Opt-in diagnostics. All values describe delivered callbacks, not presented frames.
package struct LauncherFrameTiming {
    package struct Summary: Sendable {
        package let callbacks: Int
        package let gaps: Int
        package let lateGaps: Int
        package let maxGapMS: Double
        package let resizeCalls: Int
        package let resizeP95MS: Double
        package let resizeMaxMS: Double
        package let truncated: Bool
    }

    private struct Frame: Sendable {
        let entry: Double
        let expectedStep: Double
        let nativeCost: Double?
    }

    private var frames: [Frame] = []
    private var truncated = false

    package init() { frames.reserveCapacity(256) }

    package mutating func record(entry: Double, expectedStep: Double, nativeCost: Double?) {
        guard frames.count < 256 else { truncated = true; return }
        frames.append(Frame(entry: entry, expectedStep: expectedStep, nativeCost: nativeCost))
    }

    package func summary() -> Summary {
        var gaps = 0, late = 0
        var maxGap = 0.0
        for (a, b) in zip(frames, frames.dropFirst()) {
            let gap = b.entry - a.entry
            guard gap.isFinite, gap >= 0 else { continue }
            maxGap = max(maxGap, gap)
            // A change in refresh cadence should not be mistaken for a stall.
            let budget = max(a.expectedStep, b.expectedStep)
            guard budget.isFinite, budget > 0 else { continue }
            gaps += 1
            if gap > 1.5 * budget { late += 1 }
        }
        let native = frames.compactMap(\.nativeCost).sorted()
        let p95 = native.isEmpty ? 0 : native[Int(ceil(Double(native.count) * 0.95)) - 1]
        return .init(callbacks: frames.count, gaps: gaps, lateGaps: late, maxGapMS: maxGap * 1000,
                     resizeCalls: native.count, resizeP95MS: p95 * 1000,
                     resizeMaxMS: (native.last ?? 0) * 1000, truncated: truncated)
    }
}

extension LauncherFrameTiming: Sendable {}

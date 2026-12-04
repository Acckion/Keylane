import Dispatch
import Foundation
import OSLog
import KeylaneCore

/// Activated only by an explicit diagnostic launch argument.
final class LauncherFrameTimingRecorder {
    private struct Transition: Sendable {
        let expands: Bool
        var timing = LauncherFrameTiming()
        var completed = false
    }

    private static let log = Logger(subsystem: "org.keylane.launcher", category: "launcher-frame-timing")
    private static let reporting = DispatchQueue(label: "org.keylane.launcher.frame-timing", qos: .utility)
    private var current: Transition?
    private var pending: [Transition] = []
    private var report: DispatchWorkItem?

    func begin(expands: Bool) {
        report?.cancel()
        report = nil
        current = Transition(expands: expands)
    }

    func record(entry: Double, expectedStep: Double, nativeCost: Double? = nil) {
        current?.timing.record(entry: entry, expectedStep: expectedStep, nativeCost: nativeCost)
    }

    func finish(completed: Bool) {
        guard var transition = current else { return }
        current = nil
        transition.completed = completed
        if pending.count == 32 { pending.removeFirst() }
        pending.append(transition)
        let work = DispatchWorkItem { [weak self] in self?.flush() }
        report = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75, execute: work)
    }

    private func flush() {
        guard current == nil else { return }
        report = nil
        let finished = pending
        pending.removeAll(keepingCapacity: true)
        Self.reporting.async {
            for transition in finished {
                let s = transition.timing.summary()
                let direction = transition.expands ? "expand" : "collapse"
                Self.log.notice("transition=\(direction, privacy: .public) completed=\(transition.completed, privacy: .public) callbacks=\(s.callbacks, privacy: .public) gaps=\(s.gaps, privacy: .public) late_gaps=\(s.lateGaps, privacy: .public) max_gap_ms=\(s.maxGapMS, privacy: .public) native_resize_calls=\(s.resizeCalls, privacy: .public) native_resize_p95_ms=\(s.resizeP95MS, privacy: .public) native_resize_max_ms=\(s.resizeMaxMS, privacy: .public) truncated=\(s.truncated, privacy: .public)")
            }
        }
    }
}

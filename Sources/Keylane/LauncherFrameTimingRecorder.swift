import Dispatch
import Foundation
import OSLog
import QuartzCore
import KeylaneCore

/// Activated only by an explicit diagnostic launch argument.
final class LauncherFrameTimingRecorder {
    private struct Transition: Sendable {
        let id: UInt64
        let expands: Bool
        var timing = LauncherFrameTiming()
        var completed = false
    }

    private static let log = Logger(subsystem: "org.keylane.launcher", category: "launcher-frame-timing")
    private static let reporting = DispatchQueue(label: "org.keylane.launcher.frame-timing", qos: .utility)
    private var current: Transition?
    private var pending: [Transition] = []
    private var report: DispatchWorkItem?
    private let origin = CACurrentMediaTime()
    private var ordering = LauncherFrameOrdering()
    private var nextID: UInt64 = 0

    func request(source: String) {
        ordering.append(.request(source: source, active: current?.id), at: CACurrentMediaTime() - origin)
        if current == nil { scheduleReport() }
    }

    func begin(expands: Bool) -> UInt64 {
        report?.cancel()
        report = nil
        nextID &+= 1
        current = Transition(id: nextID, expands: expands)
        ordering.append(.begin(id: nextID, expands: expands), at: CACurrentMediaTime() - origin)
        return nextID
    }

    func record(id: UInt64, entry: Double, expectedStep: Double,
                resizeStart: Double? = nil, resizeReturn: Double? = nil) {
        let cost = resizeStart.flatMap { start in resizeReturn.map { $0 - start } }
        if let resizeStart, let resizeReturn, let cost, cost >= 0.024 {
            ordering.append(.slowResize(id: id, began: resizeStart - origin), at: resizeReturn - origin)
            if current == nil { scheduleReport() }
        }
        if current?.id == id {
            current?.timing.record(entry: entry, expectedStep: expectedStep, nativeCost: cost)
        }
    }

    func finish(completed: Bool, id: UInt64? = nil) {
        guard var transition = current, id == nil || id == transition.id else { return }
        current = nil
        transition.completed = completed
        ordering.append(.end(id: transition.id, completed: completed), at: CACurrentMediaTime() - origin)
        if pending.count == 32 { pending.removeFirst() }
        pending.append(transition)
        scheduleReport()
    }

    private func scheduleReport() {
        report?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.flush() }
        report = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75, execute: work)
    }

    private func flush() {
        guard current == nil else { return }
        report = nil
        let finished = pending
        pending.removeAll(keepingCapacity: true)
        let trace = ordering
        ordering = LauncherFrameOrdering()
        Self.reporting.async {
            for entry in trace.chronologicalEntries {
                let ms = entry.at * 1000
                switch entry.event {
                case let .request(source, active):
                    Self.log.notice("order=request ms=\(ms, privacy: .public) source=\(source, privacy: .public) active_id=\(active ?? 0, privacy: .public)")
                case let .begin(id, expands):
                    Self.log.notice("order=begin ms=\(ms, privacy: .public) id=\(id, privacy: .public) expands=\(expands, privacy: .public)")
                case let .end(id, completed):
                    Self.log.notice("order=end ms=\(ms, privacy: .public) id=\(id, privacy: .public) completed=\(completed, privacy: .public)")
                case let .slowResize(id, began):
                    Self.log.notice("order=slow_resize id=\(id, privacy: .public) started_ms=\(began * 1000, privacy: .public) returned_ms=\(ms, privacy: .public)")
                }
            }
            if trace.discarded > 0 {
                Self.log.notice("order=overflow discarded=\(trace.discarded, privacy: .public)")
            }
            for transition in finished {
                let s = transition.timing.summary()
                let direction = transition.expands ? "expand" : "collapse"
                Self.log.notice("id=\(transition.id, privacy: .public) transition=\(direction, privacy: .public) completed=\(transition.completed, privacy: .public) callbacks=\(s.callbacks, privacy: .public) gaps=\(s.gaps, privacy: .public) late_gaps=\(s.lateGaps, privacy: .public) max_gap_ms=\(s.maxGapMS, privacy: .public) native_resize_calls=\(s.resizeCalls, privacy: .public) native_resize_p95_ms=\(s.resizeP95MS, privacy: .public) native_resize_max_ms=\(s.resizeMaxMS, privacy: .public) truncated=\(s.truncated, privacy: .public)")
            }
        }
    }
}

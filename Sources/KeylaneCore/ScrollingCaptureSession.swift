import Foundation

/// Session transitions shared by the native capture host and isolated regression tests.
/// Export pauses acquisition without ending the polling task; only success/cancel ends it.
public struct ScrollingCaptureSession {
    public enum Phase: Equatable { case selecting, capturing, paused, exporting, ended }
    public private(set) var generation = UUID()
    public private(set) var sampleGeneration = UUID()
    public private(set) var phase: Phase = .ended
    public private(set) var targetPID: Int32?

    public init() {}

    public static func target(current: Int32?, cached: Int32?, own: Int32) -> Int32? {
        // An unknown foreground is not evidence that Keylane is active.
        let candidate = current == own ? cached : current
        return candidate == own ? nil : candidate
    }

    public mutating func begin(target: Int32) {
        generation = UUID(); sampleGeneration = UUID(); targetPID = target; phase = .selecting
    }
    public mutating func ready() { if phase == .selecting { phase = .capturing } }
    public mutating func pause() { if phase == .capturing { sampleGeneration = UUID(); phase = .paused } }
    public mutating func resume() { if phase == .paused { phase = .capturing } }
    @discardableResult public mutating func beginExport() -> Bool {
        guard phase == .capturing || phase == .paused else { return false }
        sampleGeneration = UUID(); phase = .exporting; return true
    }
    public mutating func exportFailed() { if phase == .exporting { phase = .paused } }
    public mutating func end() { generation = UUID(); sampleGeneration = UUID(); phase = .ended; targetPID = nil }

    public func isCurrent(_ token: UUID) -> Bool { generation == token && phase != .ended }
    public func permitsSample(_ token: UUID, foreground: Int32?, targetAlive: Bool, permission: Bool) -> Bool {
        isCurrent(token) && phase == .capturing && targetAlive && permission && foreground == targetPID
    }
}

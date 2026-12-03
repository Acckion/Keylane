import Foundation

/// No title, path, process ID, native handle, or synthetic Space ID crosses the bridge.
package struct MacOSReviewedWindow: Encodable, Sendable {
    package struct Application: Encodable, Sendable {
        let name: String
        let bundleId: String?
        package init(name: String, bundleID: String?) {
            self.name = String(name.prefix(128))
            self.bundleId = bundleID.map { String($0.prefix(256)) }
        }
    }

    struct Bounds: Encodable {
        struct Position: Encodable { let x: Double; let y: Double }
        struct Size: Encodable { let width: Double; let height: Double }
        let position: Position
        let size: Size
    }

    let id: UUID
    let active: Bool
    let application: Application
    private let frame: CGRect
    private let fullScreen: Bool

    package init?(id: UUID, active: Bool, application: Application, frame: CGRect, fullScreen: Bool) {
        guard [frame.origin.x, frame.origin.y, frame.width, frame.height].allSatisfy(\.isFinite),
              frame.size.width > 0, frame.size.height > 0 else { return nil }
        self.id = id
        self.active = active
        self.application = application
        self.frame = frame
        self.fullScreen = fullScreen
    }

    /// A window on another Space can share geometry with an on-screen one.
    /// Report only unambiguous matches in both directions.
    package static func uniquelyVisibleIndices(candidates: [CGRect], onScreen: [CGRect]) -> [Int] {
        func matches(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
            abs(lhs.minX - rhs.minX) <= 2 && abs(lhs.minY - rhs.minY) <= 2
                && abs(lhs.width - rhs.width) <= 2 && abs(lhs.height - rhs.height) <= 2
        }
        return candidates.indices.filter { index in
            let screenMatches = onScreen.filter { matches($0, candidates[index]) }
            guard screenMatches.count == 1, let frame = screenMatches.first else { return false }
            return candidates.lazy.filter { matches($0, frame) }.prefix(2).count == 1
        }
    }

    private enum CodingKeys: String, CodingKey { case id, active, application, bounds, positionable, resizable, fullScreenSettable }

    package func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id.uuidString, forKey: .id)
        try values.encode(active, forKey: .active)
        try values.encode(application, forKey: .application)
        // The reviewed API currently cannot perform any of these writes.
        try values.encode(false, forKey: .positionable)
        try values.encode(false, forKey: .resizable)
        try values.encode(false, forKey: .fullScreenSettable)
        if fullScreen {
            try values.encode("fullscreen", forKey: .bounds)
        } else {
            try values.encode(Bounds(position: .init(x: frame.origin.x, y: frame.origin.y),
                                    size: .init(width: frame.width, height: frame.height)), forKey: .bounds)
        }
    }
}

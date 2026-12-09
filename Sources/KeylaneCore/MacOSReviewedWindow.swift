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
    private let positionable: Bool
    private let resizable: Bool
    private let fullScreenSettable: Bool

    package init?(id: UUID, active: Bool, application: Application, frame: CGRect, fullScreen: Bool,
                  positionable: Bool = false, resizable: Bool = false, fullScreenSettable: Bool = false) {
        guard [frame.origin.x, frame.origin.y, frame.width, frame.height].allSatisfy(\.isFinite),
              frame.size.width > 0, frame.size.height > 0 else { return nil }
        self.id = id
        self.active = active
        self.application = application
        self.frame = frame
        self.fullScreen = fullScreen
        self.positionable = positionable
        self.resizable = resizable
        self.fullScreenSettable = fullScreenSettable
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
        try values.encode(positionable, forKey: .positionable)
        try values.encode(resizable, forKey: .resizable)
        try values.encode(fullScreenSettable, forKey: .fullScreenSettable)
        if fullScreen {
            try values.encode("fullscreen", forKey: .bounds)
        } else {
            try values.encode(Bounds(position: .init(x: frame.origin.x, y: frame.origin.y),
                                    size: .init(width: frame.width, height: frame.height)), forKey: .bounds)
        }
    }
}

package struct MacOSReviewedWindowChange: Decodable, Sendable {
    package struct Geometry: Decodable, Sendable {
        struct Position: Decodable, Sendable { let x: Double?; let y: Double? }
        struct Size: Decodable, Sendable { let width: Double?; let height: Double? }
        let position: Position?
        let size: Size?
        var valid: Bool {
            let coordinates = [position?.x, position?.y].compactMap { $0 }
            let dimensions = [size?.width, size?.height].compactMap { $0 }
            return (!coordinates.isEmpty || !dimensions.isEmpty)
                && coordinates.allSatisfy { $0.isFinite && abs($0) <= 100_000 }
                && dimensions.allSatisfy { $0.isFinite && (1...32_768).contains($0) }
        }

        package func applying(to frame: CGRect, displays: [CGRect]) -> CGRect? {
            let next = CGRect(x: position?.x ?? frame.origin.x, y: position?.y ?? frame.origin.y,
                              width: size?.width ?? frame.width, height: size?.height ?? frame.height)
            guard displays.contains(where: {
                let overlap = $0.intersection(next)
                return !overlap.isNull && overlap.width >= min(32, next.width) && overlap.height >= min(32, next.height)
            }) else { return nil }
            return next
        }
    }

    package enum Bounds: Sendable { case geometry(Geometry), fullscreen }
    package let id: UUID
    package let bounds: Bounds
    package static let capability = "desktop.windows.write"
    private enum Keys: String, CodingKey { case id, bounds, desktopId }

    package init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Keys.self)
        id = try fields.decode(UUID.self, forKey: .id)
        guard !fields.contains(.desktopId) else {
            throw DecodingError.dataCorruptedError(forKey: .desktopId, in: fields, debugDescription: "Desktop moves are unavailable")
        }
        if (try? fields.decode(String.self, forKey: .bounds)) == "fullscreen" {
            bounds = .fullscreen
        } else {
            let geometry = try fields.decode(Geometry.self, forKey: .bounds)
            guard geometry.valid else {
                throw DecodingError.dataCorruptedError(forKey: .bounds, in: fields, debugDescription: "Invalid window bounds")
            }
            bounds = .geometry(geometry)
        }
    }
}

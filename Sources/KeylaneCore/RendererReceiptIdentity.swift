import Foundation

/// App-owned renderer archive identity carried only by explicitly scoped receipts.
package struct RendererReceiptIdentity: Codable, Equatable, Sendable {
    package struct Archive: Codable, Equatable, Sendable {
        package let name: String
        package let version: String
        package let integrity: String
    }
    package let profile: String
    package let archives: [Archive]
    package static let react1931 = Self(profile: "react-19.3.1-v1", archives: [
        .init(name: "react", version: "19.3.1", integrity: "sha512-QNhWdt7nrgVWWQG58QuGsAR3jv3Hbe4mb4vz7w2csnHavciZJgda1CPNaldF6eVxv90ud3jUXpKlHL69gO38yw=="),
        .init(name: "react-reconciler", version: "0.33.0", integrity: "sha512-KetWRytFv1epdpJc3J4G75I4WrplZE5jOL7Yq0p34+OVOKF4Se7WrdIdVC45XsSSmUTlht2FM/fM1FZb1mfQeA=="),
        .init(name: "scheduler", version: "0.27.0", integrity: "sha512-eNv+WrVbKu1f3vbYJT/xtiF5syA5HPIMtf9IgY/nKg0sWqzAUEvqY/xm7OcZc/qafLx/iO9FgOmeSAp4v5ti/Q==")
    ])
    package var isSupported: Bool { self == .react1931 }
}

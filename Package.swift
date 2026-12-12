// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Keylane",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "Keylane", targets: ["Keylane"]),
        .executable(name: "keylane-extension", targets: ["KeylaneExtensionCLI"]),
        .executable(name: "keylane-extension-run", targets: ["KeylaneExtensionRunHelper"]),
        .executable(name: "keylane-extension-build", targets: ["KeylaneExtensionBuildHelper"]),
    ],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", exact: "6.2.2"),
    ],
    targets: [
        .target(name: "KeylaneBootstrapWire"),
        .target(name: "KeylaneCore", dependencies: ["KeylaneBootstrapWire"], linkerSettings: [.linkedLibrary("sqlite3")]),
        .target(name: "KeylaneProviderConfig", dependencies: [.product(name: "Yams", package: "Yams")]),
        .executableTarget(name: "Keylane", dependencies: ["KeylaneCore", "KeylaneProviderConfig"]),
        .executableTarget(name: "KeylaneExtensionCLI", dependencies: ["KeylaneCore"]),
        .executableTarget(name: "KeylaneExtensionRunHelper", dependencies: ["KeylaneBootstrapWire"], linkerSettings: [.linkedLibrary("sqlite3"), .linkedLibrary("z")]),
        .executableTarget(name: "KeylaneExtensionBuildHelper", dependencies: ["KeylaneCore"]),
        .testTarget(name: "KeylaneBootstrapWireTests", dependencies: ["KeylaneBootstrapWire"]),
        .testTarget(name: "KeylaneCoreTests", dependencies: ["KeylaneCore"]),
        .testTarget(name: "KeylaneProviderConfigTests", dependencies: ["KeylaneProviderConfig"]),
    ],
    swiftLanguageModes: [.v5]
)

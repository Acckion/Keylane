import Foundation

/// Node-style imports share the runner's guest-local Console object.
package enum MacOSNodeConsole {
    static let root = "node_modules/@keylane/node-console"
    package static let file = MacOSExtensionBuild.File(
        path: root + "/index.cjs", body: Data("module.exports = globalThis.console;".utf8)
    )
}

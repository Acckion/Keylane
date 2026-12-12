import Darwin
import Foundation
import JavaScriptCore

struct RuntimeOSProvider {
    var profile: () -> [String: Any]
    var cpu: () -> [[String: Any]]?
    var interfaces: () -> [[String: Any]]?

    static let host = Self(
        profile: {
            let files = FileManager.default
            return [
                "hostname": ProcessInfo.processInfo.hostName,
                "username": NSUserName(), "uid": getuid(), "gid": getgid(),
                "homedir": files.homeDirectoryForCurrentUser.path,
                "tmpdir": files.temporaryDirectory.path,
                "shell": ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
            ]
        },
        cpu: RuntimeSystemStats.cpus,
        interfaces: RuntimeSystemStats.networkInterfaces
    )
}

/// No network or filesystem authority is implied by these read-only observations.
func installRuntimeOSProfile(
    in api: JSValue, profile: Bool, cpu: Bool, interfaces: Bool, provider: RuntimeOSProvider = .host
) {
    func encode(_ value: Any) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: value), data.count <= 1_048_576 else { return nil }
        return String(data: data, encoding: .utf8)
    }
    if profile, let boot = encode(provider.profile()) {
        api.setObject(boot, forKeyedSubscript: "osProfile" as NSString)
    }
    func install(_ key: String, sample: @escaping () -> [[String: Any]]?) {
        let read: @convention(block) () -> String? = { sample().flatMap(encode) }
        api.setObject(read, forKeyedSubscript: key as NSString)
    }
    if cpu { install("osCPU", sample: provider.cpu) }
    if interfaces { install("osInterfaces", sample: provider.interfaces) }
}

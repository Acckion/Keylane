import Darwin
import Foundation
import JavaScriptCore

struct RuntimeProcessIdentity: Sendable {
    let uid: uid_t
    let gid: gid_t
    let euid: uid_t
    let egid: gid_t
    let groups: [gid_t]
}

struct RuntimeProcessIdentityProvider: Sendable {
    let read: @Sendable () -> RuntimeProcessIdentity?

    static let host = Self {
        let capacity = getgroups(0, nil)
        guard capacity >= 0, Int(capacity) <= Int(NGROUPS_MAX) else { return nil }
        var buffer = [gid_t](repeating: 0, count: Int(capacity))
        let count = buffer.withUnsafeMutableBufferPointer { getgroups(capacity, $0.baseAddress) }
        guard count >= 0, count <= capacity else { return nil }
        return RuntimeProcessIdentity(
            uid: getuid(), gid: getgid(), euid: geteuid(), egid: getegid(),
            groups: Array(buffer.prefix(Int(count)))
        )
    }
}

/// Expose a numeric snapshot only in the authorized context. A failed group
/// query invalidates the whole snapshot, including the scalar credentials.
func installRuntimeProcessIdentity(
    in api: JSValue, allowed: Bool, provider: RuntimeProcessIdentityProvider = .host
) {
    guard allowed, let identity = provider.read() else {
        api.deleteProperty("processIdentity")
        return
    }
    let snapshot: [String: Any] = [
        "uid": NSNumber(value: identity.uid), "gid": NSNumber(value: identity.gid),
        "euid": NSNumber(value: identity.euid), "egid": NSNumber(value: identity.egid),
        "groups": identity.groups.map { NSNumber(value: $0) }
    ]
    api.setObject(snapshot, forKeyedSubscript: "processIdentity" as NSString)
}

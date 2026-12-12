import Foundation
import JavaScriptCore
import Security

/// Gives each invocation fresh random UUID v4 values; no machine identity is used.
func installRuntimeUUID(in api: JSValue) {
    let next: @convention(block) () -> String? = {
        var bytes = [UInt8](repeating: 0, count: 16)
        let status = bytes.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
        }
        guard status == errSecSuccess else { return nil }
        bytes[6] = (bytes[6] & 0x0f) | 0x40
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        let hex = bytes.map { String(format: "%02x", $0) }
        return hex[0..<4].joined() + "-" + hex[4..<6].joined() + "-" + hex[6..<8].joined() + "-" + hex[8..<10].joined() + "-" + hex[10..<16].joined()
    }
    api.setObject(next, forKeyedSubscript: "randomUUID" as NSString)
}

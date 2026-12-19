import Foundation
import JavaScriptCore
import Security

private func secureRandomData(count: Int) -> Data? {
    guard (0...256 * 1024).contains(count) else { return nil }
    if count == 0 { return Data() }
    var bytes = Data(count: count)
    let status = bytes.withUnsafeMutableBytes { buffer in
        SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
    }
    return status == errSecSuccess ? bytes : nil
}

func installRuntimeRandomID(in api: JSValue) {
    let randomID: @convention(block) (JSValue) -> String? = { length in
        guard length.isNumber, let size = Int(exactly: length.toDouble()),
              (0...65536).contains(size) else { return nil }
        guard size > 0 else { return "" }
        guard let bytes = secureRandomData(count: (size * 3 + 3) / 4) else { return nil }
        let encoded = bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
        return String(encoded.prefix(size))
    }
    api.setObject(randomID, forKeyedSubscript: "randomID" as NSString)
}

func installRuntimeSecureRandom(in api: JSValue) {
    let generate: @convention(block) (JSValue) -> String? = { length in
        guard length.isNumber, let count = Int(exactly: length.toDouble()),
              let bytes = secureRandomData(count: count) else { return nil }
        return bytes.base64EncodedString()
    }
    api.setObject(generate, forKeyedSubscript: "secureRandomBase64" as NSString)
}

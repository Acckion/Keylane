import Foundation
import CommonCrypto
import CryptoKit
import JavaScriptCore

/// Bounded AES on guest-supplied bytes; no filesystem or network access.
func installRuntimeCipher(in api: JSValue) {
    struct Request: Decodable {
        let mode: String, decrypt: Bool, key: String, iv: String, data: String, aad: String, tag: String?
        let padding: Bool
    }
    let execute: @convention(block) (String) -> String? = { text in
        guard text.utf8.count <= 1_100_000, let json = text.data(using: .utf8),
              let request = try? JSONDecoder().decode(Request.self, from: json),
              let key = Data(base64Encoded: request.key), [16, 24, 32].contains(key.count),
              let iv = Data(base64Encoded: request.iv), iv.count <= 1024,
              let input = Data(base64Encoded: request.data), input.count <= 256 * 1024,
              let aad = Data(base64Encoded: request.aad), aad.count <= 256 * 1024,
              input.count + aad.count <= 256 * 1024 else { return nil }
        func reply(_ data: Data? = nil, tag: Data? = nil, error: String? = nil) -> String? {
            var object = [String: String]()
            if let data { object["data"] = data.base64EncodedString() }
            if let tag { object["tag"] = tag.base64EncodedString() }
            if let error { object["error"] = error }
            guard let encoded = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]), let result = String(data: encoded, encoding: .utf8) else { return nil }
            return result
        }
        if request.mode == "gcm" {
            guard iv.count >= 12, let nonce = try? AES.GCM.Nonce(data: iv) else { return nil }
            let symmetric = SymmetricKey(data: key)
            if request.decrypt {
                guard let text = request.tag, let tag = Data(base64Encoded: text), tag.count == 16,
                      let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: input, tag: tag),
                      let plaintext = try? AES.GCM.open(box, using: symmetric, authenticating: aad) else { return reply(error: "authentication") }
                return reply(plaintext)
            }
            guard let sealed = try? AES.GCM.seal(input, using: symmetric, nonce: nonce, authenticating: aad) else { return nil }
            return reply(sealed.ciphertext, tag: sealed.tag)
        }
        guard ["cbc", "ecb"].contains(request.mode), (request.mode == "ecb" && iv.isEmpty) || (request.mode == "cbc" && iv.count == 16) else { return nil }
        if (!request.padding || request.decrypt) && !input.count.isMultiple(of: 16) { return reply(error: "alignment") }
        if request.decrypt && request.padding && input.isEmpty { return reply(error: "alignment") }
        if !request.padding && input.isEmpty { return reply(Data()) }
        if !request.decrypt && request.padding && input.count >= 256 * 1024 { return reply(error: "limit") }
        var options = CCOptions(0)
        if request.mode == "ecb" { options |= CCOptions(kCCOptionECBMode) }
        if request.padding && !request.decrypt { options |= CCOptions(kCCOptionPKCS7Padding) }
        var output = Data(count: input.count + 16), count = 0
        let capacity = output.count
        let status = output.withUnsafeMutableBytes { out in
            key.withUnsafeBytes { k in iv.withUnsafeBytes { v in input.withUnsafeBytes { i in
                CCCrypt(CCOperation(request.decrypt ? kCCDecrypt : kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), options,
                    k.baseAddress, key.count, request.mode == "ecb" ? nil : v.baseAddress,
                    i.baseAddress, input.count, out.baseAddress, capacity, &count)
            } } }
        }
        if status == kCCAlignmentError { return reply(error: "alignment") }
        guard status == kCCSuccess else { return nil }
        output.count = count
        if request.decrypt && request.padding {
            guard let byte = output.last else { return reply(error: "padding") }
            let n = Int(byte)
            var mismatch: UInt8 = 0
            for index in 1...16 {
                let mask = UInt8(truncatingIfNeeded: -(index <= n ? 1 : 0))
                mismatch |= (output[output.count - index] ^ byte) & mask
            }
            guard (1...16).contains(n), mismatch == 0 else { return reply(error: "padding") }
            output.removeLast(n)
        }
        return reply(output)
    }
    api.setObject(execute, forKeyedSubscript: "aesCipher" as NSString)
}

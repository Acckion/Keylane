import Foundation
import CryptoKit
import CommonCrypto
import JavaScriptCore

/// Bind the same local primitives before freezing either kind of guest context.
func installRuntimeCrypto(in api: JSValue) {
    installRuntimeRandomID(in: api)
    installRuntimeSecureRandom(in: api)
    installRuntimeUUID(in: api)
    installRuntimeHash(in: api)
    installRuntimeCipher(in: api)
    installRuntimeTimingSafeEqual(in: api)
}

/// Computes digests solely over bytes supplied by the invoking extension.
func installRuntimeHash(in api: JSValue) {
    func decodeHex(_ input: String, limit: Int) -> Data? {
        let length = input.utf8.count
        guard length <= limit * 2, length.isMultiple(of: 2) else { return nil }
        func digit(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 48...57: return byte - 48
            case 65...70: return byte - 55
            case 97...102: return byte - 87
            default: return nil
            }
        }
        var data = Data()
        data.reserveCapacity(length / 2)
        var inputBytes = input.utf8.makeIterator()
        while let first = inputBytes.next() {
            guard let second = inputBytes.next(), let high = digit(first), let low = digit(second) else { return nil }
            data.append(high << 4 | low)
        }
        return data
    }
    let compute: @convention(block) (String, String) -> String? = { name, input in
        #if KEYLANE_LOCAL_STORE_TEST
        let limit = 1024 * 1024
        #else
        let limit = 256 * 1024
        #endif
        guard let data = decodeHex(input, limit: limit) else { return nil }
        let bytes: [UInt8]
        switch name {
        case "md5": bytes = Array(Insecure.MD5.hash(data: data))
        case "sha1": bytes = Array(Insecure.SHA1.hash(data: data))
        case "sha256": bytes = Array(SHA256.hash(data: data))
        case "sha384": bytes = Array(SHA384.hash(data: data))
        case "sha512": bytes = Array(SHA512.hash(data: data))
        default: return nil
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
    let authenticate: @convention(block) (String, String, String) -> String? = { name, input, keyHex in
        #if KEYLANE_LOCAL_STORE_TEST
        let messageLimit = 1024 * 1024, keyLimit = 1024 * 1024
        #else
        let messageLimit = 256 * 1024, keyLimit = 64 * 1024
        #endif
        guard let data = decodeHex(input, limit: messageLimit),
              let key = decodeHex(keyHex, limit: keyLimit) else { return nil }
        let secret = SymmetricKey(data: key)
        let bytes: [UInt8]
        switch name {
        case "md5": bytes = Array(HMAC<Insecure.MD5>.authenticationCode(for: data, using: secret))
        case "sha1": bytes = Array(HMAC<Insecure.SHA1>.authenticationCode(for: data, using: secret))
        case "sha256": bytes = Array(HMAC<SHA256>.authenticationCode(for: data, using: secret))
        case "sha384": bytes = Array(HMAC<SHA384>.authenticationCode(for: data, using: secret))
        case "sha512": bytes = Array(HMAC<SHA512>.authenticationCode(for: data, using: secret))
        default: return nil
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
    // Limit both input size and PBKDF2 block-round work before native allocation.
    let derive: @convention(block) (String, String, String, JSValue, JSValue) -> String? = { name, passwordHex, saltHex, roundValue, lengthValue in
        guard roundValue.isNumber, lengthValue.isNumber,
              let rounds = Int(exactly: roundValue.toDouble()),
              let length = Int(exactly: lengthValue.toDouble()),
              (1...1_000_000).contains(rounds), (0...65_536).contains(length),
              let password = decodeHex(passwordHex, limit: 64 * 1024),
              let salt = decodeHex(saltHex, limit: 64 * 1024) else { return nil }
        let prf: CCPseudoRandomAlgorithm, digestLength: Int
        switch name {
        case "sha1": prf = CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1); digestLength = 20
        case "sha224": prf = CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA224); digestLength = 28
        case "sha256": prf = CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256); digestLength = 32
        case "sha384": prf = CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA384); digestLength = 48
        case "sha512": prf = CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512); digestLength = 64
        default: return nil
        }
        let blocks = (length + digestLength - 1) / digestLength
        guard blocks == 0 || rounds <= 1_000_000 / blocks else { return nil }
        if length == 0 { return "" }
        var output = Data(count: length)
        let status = output.withUnsafeMutableBytes { destination in
            password.withUnsafeBytes { pass in
                salt.withUnsafeBytes { saltBytes in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                        pass.baseAddress?.assumingMemoryBound(to: CChar.self), password.count,
                        saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                        prf, UInt32(rounds), destination.baseAddress?.assumingMemoryBound(to: UInt8.self), length)
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return output.map { String(format: "%02x", $0) }.joined()
    }
    api.setObject(derive, forKeyedSubscript: "pbkdf2Hex" as NSString)
    api.setObject(authenticate, forKeyedSubscript: "hmacHex" as NSString)
    api.setObject(compute, forKeyedSubscript: "digestHex" as NSString)
}

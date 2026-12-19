import Foundation
import JavaScriptCore
import zlib

/// A bounded, in-memory bridge. It performs no filesystem or process access.
enum RuntimeZlib {
    private static let maxInput = 256 * 1024
    private static let maxOutput = 1024 * 1024
    private static let chunkSize = 16 * 1024

    static func run(method: String, input: String) -> String {
        guard input.utf8.count <= ((maxInput + 2) / 3) * 4 else { return failure("ERR_BUFFER_TOO_LARGE") }
        guard let bytes = Data(base64Encoded: input), bytes.base64EncodedString() == input else { return failure("ERR_INVALID_ARG_VALUE") }
        guard bytes.count <= maxInput else { return failure("ERR_BUFFER_TOO_LARGE") }
        let mode: (compress: Bool, window: Int32)
        switch method {
        case "gzip": mode = (true, 31)
        case "gunzip": mode = (false, 31)
        case "deflate": mode = (true, 15)
        case "inflate":
            // Select framing once. Never retry a failed wrapped checksum as raw DEFLATE.
            let wrapped = bytes.first.map { $0 & 0x0f == UInt8(Z_DEFLATED) } ?? false
            mode = (false, wrapped ? 15 : -15)
        case "deflateRaw": mode = (true, -15)
        case "inflateRaw": mode = (false, -15)
        default: return failure("ERR_INVALID_ARG_VALUE")
        }
        var stream = z_stream()
        let initialized = mode.compress
          ? deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, mode.window, 8, Z_DEFAULT_STRATEGY, zlibVersion(), Int32(MemoryLayout<z_stream>.size))
          : inflateInit2_(&stream, mode.window, zlibVersion(), Int32(MemoryLayout<z_stream>.size))
        guard initialized == Z_OK else { return failure("Z_BUF_ERROR") }
        defer { if mode.compress { deflateEnd(&stream) } else { inflateEnd(&stream) } }
        let deadline = ContinuousClock.now + .milliseconds(250)
        var output = Data()
        var firstMemberSize: Int?
        let code: String? = bytes.withUnsafeBytes { inputBytes in
            let base = inputBytes.bindMemory(to: Bytef.self).baseAddress
            var supplied = 0
            var chunk = [UInt8](repeating: 0, count: chunkSize)
            for _ in 0..<1024 {
                guard ContinuousClock.now < deadline else { return "Z_BUF_ERROR" }
                if stream.avail_in == 0, supplied < inputBytes.count {
                    let count = min(4096, inputBytes.count - supplied)
                    stream.next_in = UnsafeMutablePointer(mutating: base!.advanced(by: supplied))
                    stream.avail_in = uInt(count)
                    supplied += count
                }
                let before = stream.avail_in
                let result = chunk.withUnsafeMutableBytes { outputBytes -> Int32 in
                    stream.next_out = outputBytes.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(outputBytes.count)
                    return mode.compress ? deflate(&stream, supplied == inputBytes.count ? Z_FINISH : Z_NO_FLUSH) : inflate(&stream, Z_NO_FLUSH)
                }
                guard ContinuousClock.now < deadline else { return "Z_BUF_ERROR" }
                let count = chunk.count - Int(stream.avail_out)
                guard count <= maxOutput - output.count else { return "ERR_BUFFER_TOO_LARGE" }
                output.append(contentsOf: chunk.prefix(count))
                if result == Z_STREAM_END {
                    let consumed = supplied - Int(stream.avail_in)
                    if consumed == inputBytes.count { return nil }
                    // The first complete RFC 1950/1951 stream is the input.
                    // zlib already verified the wrapper checksum when present.
                    if method == "inflate" || method == "inflateRaw" { return nil }
                    // Accept zero padding after the last gzip member. Do not
                    // ignore non-zero trailing bytes or weaken member checks.
                    if method == "gunzip", inputBytes[consumed] == 0 {
                        var cursor = consumed
                        while cursor < inputBytes.count {
                            if cursor & 4095 == 0, ContinuousClock.now >= deadline { return "Z_BUF_ERROR" }
                            guard inputBytes[cursor] == 0 else { return "Z_DATA_ERROR" }
                            cursor += 1
                        }
                        return nil
                    }
                    // Only gunzip accepts concatenation, and only another gzip
                    // header. Keep the original output/time/iteration budgets.
                    guard method == "gunzip", inputBytes.count - consumed >= 2,
                          inputBytes[consumed] == 0x1f, inputBytes[consumed + 1] == 0x8b else { return "Z_DATA_ERROR" }
                    // Report the boundary only after validating every member and its trailer.
                    if firstMemberSize == nil { firstMemberSize = output.count }
                    let next = stream.next_in, remaining = stream.avail_in
                    guard inflateReset2(&stream, mode.window) == Z_OK else { return "Z_BUF_ERROR" }
                    stream.next_in = next
                    stream.avail_in = remaining
                    continue
                }
                if result == Z_DATA_ERROR || result == Z_NEED_DICT { return "Z_DATA_ERROR" }
                guard result == Z_OK, count > 0 || stream.avail_in < before else { return "Z_BUF_ERROR" }
            }
            return "Z_BUF_ERROR"
        }
        if let code { return failure(code) }
        let boundary = firstMemberSize.map { ",\"firstMemberSize\":\($0)" } ?? ""
        return "{\"data\":\"" + output.base64EncodedString() + "\"" + boundary + "}"
    }

    private static func failure(_ code: String) -> String { "{\"code\":\"" + code + "\"}" }
}

func installRuntimeZlib(in api: JSValue) {
    let operation: @convention(block) (JSValue, JSValue) -> String = { method, input in
        guard method.isString, input.isString, let name = method.toString(), let data = input.toString() else {
            return "{\"code\":\"ERR_INVALID_ARG_VALUE\"}"
        }
        return RuntimeZlib.run(method: name, input: data)
    }
    api.setObject(operation, forKeyedSubscript: "zlib" as NSString)
}

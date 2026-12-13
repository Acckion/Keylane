#if KEYLANE_LOCAL_STORE_TEST
import Darwin
import Foundation
import JavaScriptCore

func installTrialProcessBridge(_ api: JSValue) {
    guard getenv("KEYLANE_TRIAL_PROCESS_FD") != nil, fcntl(5, F_GETFD) >= 0 else { return }
    let exchange: @convention(block) (JSValue) -> String? = { value in
        guard value.isString, let text = value.toString(), text.utf8.count < 65536, !text.contains("\n") else { return nil }
        let frame = Data((text + "\n").utf8)
        guard frame.withUnsafeBytes({ Darwin.write(5, $0.baseAddress!, $0.count) }) == frame.count else { return nil }
        var reply = Data(), chunk = [UInt8](repeating: 0, count: 8192)
        repeat {
            let n = Darwin.read(5, &chunk, chunk.count)
            guard n > 0, reply.count + n <= 65536 else { return nil }
            reply.append(contentsOf: chunk.prefix(n))
        } while reply.last != 10
        return String(data: reply, encoding: .utf8)
    }
    api.setObject(exchange, forKeyedSubscript: "trialProcess" as NSString)
}
#endif

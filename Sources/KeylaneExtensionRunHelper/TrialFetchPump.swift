#if KEYLANE_LOCAL_STORE_TEST
import Darwin
import Foundation
import JavaScriptCore

/// All promise callbacks run on the same thread as the guest JSContext.
final class TrialFetchPump {
    private var callbacks = [Int: JSValue]()
    private var input = Data()
    private var closed = false
    var pending: Bool { !callbacks.isEmpty }

    init?(_ api: JSValue) {
        guard getenv("KEYLANE_TRIAL_FETCH_FD") != nil, fcntl(6, F_GETFD) >= 0 else { return nil }
        let start: @convention(block) (Int32, JSValue, JSValue) -> Bool = { [weak self] number, value, callback in
            let id = Int(number)
            guard let self, !closed, (1...64).contains(id), callbacks.count < 4,
                  callbacks[id] == nil, value.isString, let text = value.toString(),
                  text.utf8.count <= 32768, !text.contains("\n"), send(text) else { return false }
            callbacks[id] = callback
            return true
        }
        let cancel: @convention(block) (Int32) -> Void = { [weak self] number in
            guard let self, callbacks.removeValue(forKey: Int(number)) != nil else { return }
            _ = send(#"{"kind":"cancel","id":\#(number)}"#)
        }
        api.setObject(start, forKeyedSubscript: "startFetch" as NSString)
        api.setObject(cancel, forKeyedSubscript: "cancelFetch" as NSString)
    }

    private func send(_ text: String) -> Bool {
        let frame = Data((text + "\n").utf8)
        return frame.withUnsafeBytes { write(6, $0.baseAddress!, $0.count) } == frame.count
    }

    func step() {
        var item = pollfd(fd: 6, events: Int16(POLLIN), revents: 0)
        guard poll(&item, 1, 10) > 0 else { return }
        var buffer = [UInt8](repeating: 0, count: 8192)
        let n = read(6, &buffer, buffer.count)
        guard n > 0, input.count + n <= 128 * 1024 else {
            closed = true
            let waiting = callbacks
            callbacks.removeAll()
            for callback in waiting.values { callback.call(withArguments: [#"{"error":"unavailable"}"#]) }
            return
        }
        input.append(contentsOf: buffer.prefix(n))
        while let end = input.firstIndex(of: 10) {
            let line = input[..<end]
            input.removeSubrange(...end)
            if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
               let id = object["id"] as? Int, let callback = callbacks.removeValue(forKey: id) {
                callback.call(withArguments: [String(decoding: line, as: UTF8.self)])
            }
        }
    }
}
#endif

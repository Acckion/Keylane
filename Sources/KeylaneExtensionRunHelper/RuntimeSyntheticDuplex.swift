import Darwin
import Foundation
import JavaScriptCore
import KeylaneBootstrapWire

/// Isolated synthetic delegate fixture. All JS and codec operations stay on the JSC thread.
final class RuntimeSyntheticDuplex {
    private struct Pending { let id: Int; let resolve: JSValue; let reject: JSValue }
    private var codec: MacOSNoViewDuplexCodec
    private var nextID = 0
    private var pending: Pending?
    private var outbound = [Data](), inbound = Data()
    private let bound: Int
    private let session: UUID
    private var fragment: FragmentedReply.Receiver?
    private var failed = false
    private var stopAfterOutput = false
    init?(session: UUID) {
        let pipeBound = fpathconf(STDOUT_FILENO, _PC_PIPE_BUF)
        guard pipeBound > 0, fcntl(STDIN_FILENO, F_SETFL, O_NONBLOCK) == 0,
              fcntl(STDOUT_FILENO, F_SETFL, O_NONBLOCK) == 0 else { return nil }
        self.session = session; bound = min(Int(pipeBound), 512); codec = .init(role: .guest, session: session)
    }
    private func enqueue(_ frame: MacOSNoViewDuplexCodec.Frame) -> Bool {
        guard !failed, outbound.count < 4 else { return false }
        var candidate = codec
        guard let bytes = try? candidate.encode(frame), bytes.count <= bound else { return false }
        codec = candidate; outbound.append(bytes); return true
    }
    private func fetchPayload(_ bytes: Data, id: Int) -> Data? {
        guard bytes.count <= 256,
              var request = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              Set(request.keys) == ["url", "method", "headers"],
              request["url"] is String, request["method"] as? String == "GET",
              request["headers"] is [String: String] else { return nil }
        request["kind"] = "fetch"
        request["id"] = id
        guard let payload = try? JSONSerialization.data(withJSONObject: request, options: [.withoutEscapingSlashes]),
              payload.count <= 256 else { return nil }
        return payload
    }

    func install(in context: JSContext, api: JSValue) -> Bool {
        let fetch = CommandLine.arguments.dropFirst() == ["--reviewed-no-view-synthetic-fetch"]
        let start: @convention(block) (JSValue, JSValue, JSValue) -> Int = { [weak self] value, resolve, reject in
            guard let self, !self.stopAfterOutput, value.isString, let text = value.toString(),
                  let bytes = text.data(using: .utf8), !bytes.isEmpty,
                  self.pending == nil, self.nextID < 64 else { return 0 }
            let id = self.nextID + 1
            // Only the synthetic fetch path wraps a request. Raw codec fixtures keep their original payload.
            guard let payload = fetch ? self.fetchPayload(bytes, id: id) : Optional(bytes),
                  self.enqueue(.init(kind: .request, id: id, payload: payload)) else { return 0 }
            self.nextID = id
            self.pending = .init(id: id, resolve: resolve, reject: reject)
            return id
        }
        let cancel: @convention(block) (Int) -> Bool = { [weak self] id in
            guard let self, let item=self.pending, item.id==id,
                  self.enqueue(.init(kind:.cancel,id:id,payload:nil)) else { return false }
            if self.fragment != nil {
                self.fragment?.retire(); self.stopAfterOutput = true; self.pending=nil
                // Wait for the host to retire the session after it observes the cancel frame.
                return true
            }
            self.pending=nil; item.reject.call(withArguments:["cancelled"]); return true
        }
        guard let bind = context.evaluateScript(#"""
        (start,cancel) => function(value) {
          let id=0;
          const promise=new Promise((resolve,reject)=>{id=start(value,resolve,reject);if(!id)reject(new Error('request rejected'));});
          return {id,promise,cancel:()=>cancel(id)};
        }
        """#), let function = bind.call(withArguments:[start,cancel]), !function.isUndefined else {return false}
        let key = fetch ? "syntheticFetchRead" : "syntheticRead"
        api.setObject(function, forKeyedSubscript: key as NSString)
        return true
    }
    var hasPending: Bool { pending != nil }
    var hasOutput: Bool { !outbound.isEmpty }
    func finish() -> Bool { pending == nil && enqueue(.init(kind:.finish,id:nil,payload:nil)) }
    func step(keepGoing: () -> Bool = { true }) -> Bool {
        guard !failed else { return false }
        var pollers = [pollfd(fd:keepGoing() ? STDIN_FILENO : -1,events:Int16(POLLIN),revents:0),pollfd(fd:outbound.isEmpty ? -1 : STDOUT_FILENO,events:Int16(POLLOUT),revents:0)]
        let ready = Darwin.poll(&pollers,nfds_t(pollers.count),20)
        if ready < 0 { return errno == EINTR }
        if pollers[1].revents != 0, let first=outbound.first {
            let count=first.withUnsafeBytes { Darwin.write(STDOUT_FILENO,$0.baseAddress!,first.count) }
            if count == first.count { outbound.removeFirst() }
            else if count < 0 && (errno==EAGAIN || errno==EINTR) {} else {failed=true;return false}
        }
        if stopAfterOutput && outbound.isEmpty {
            if pollers[0].revents != 0 {
                var discard=[UInt8](repeating:0,count:512); let count=Darwin.read(STDIN_FILENO,&discard,discard.count)
                if count == 0 || (count < 0 && errno != EAGAIN && errno != EINTR) { failed=true; return false }
            }
            return true
        }
        if pollers[0].revents != 0 {
            var buf=[UInt8](repeating:0,count:512);let count=Darwin.read(STDIN_FILENO,&buf,buf.count)
            if count < 0 && (errno==EAGAIN || errno==EINTR) {return true}
            guard count > 0 else {failed=true;return false}
            inbound.append(contentsOf:buf.prefix(count))
            while let newline=inbound.firstIndex(of:10) {
                guard inbound.distance(from: inbound.startIndex, to: newline) < 512 else {failed=true;return false}
                guard keepGoing() else { failed=true; return false }
                let line=Data(inbound[...newline]);inbound.removeSubrange(...newline)
                let typed: Data
                if fragment != nil || line.first == 66 {
                    if fragment == nil {
                        guard let item = pending, let receiver = try? FragmentedReply.Receiver(session:session,id:item.id) else {failed=true;return false}
                        fragment = receiver
                    }
                    do {
                        guard let complete = try fragment?.accept(line) else { continue }
                        fragment = nil; typed = complete
                    } catch { failed=true;return false }
                } else { typed = line }
                guard let disposition=try? codec.accept(typed) else {failed=true;return false}
                switch disposition {
                case .discard: break
                case .deliver(let frame):
                    guard frame.kind == .reply, let item=pending, item.id==frame.id,
                          let payload=frame.payload, let text=String(data:payload,encoding:.utf8) else {failed=true;return false}
                    pending=nil; item.resolve.call(withArguments:[text])
                }
            }
            guard inbound.count < 512 else {failed=true;return false}
        }
        return !failed
    }
}

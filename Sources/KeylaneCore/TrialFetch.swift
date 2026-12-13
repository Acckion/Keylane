#if KEYLANE_LOCAL_STORE_TEST
import Darwin
import Foundation

final class TrialPermission: @unchecked Sendable {
    private let key: String
    init(key: String) { self.key = key }
    private let lock = NSLock()
    private var generation = 0
    var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { lock.withLock { generation &+= 1; UserDefaults.standard.set(newValue, forKey: key) } }
    }
    func lease(_ ticket: StoreGuestRunTicket) -> (@Sendable () -> Bool)? {
        lease(whileCurrent: { ticket.isCurrent() })
    }

    func lease(whileCurrent current: @escaping @Sendable () -> Bool) -> (@Sendable () -> Bool)? {
        lock.withLock {
            guard enabled else { return nil }
            let epoch = generation
            return { @Sendable [self] in current() && lock.withLock { epoch == generation && enabled } }
        }
    }
}

package struct TrialFetch: Sendable {
    private static let permission = TrialPermission(key: "extensions.trial.publicHTTPS.v1")
    package static var enabled: Bool {
        get { permission.enabled }
        set { permission.enabled = newValue }
    }
    static func lease(_ ticket: StoreGuestRunTicket) -> Self? {
        permission.lease(ticket).map { Self(allowed: $0) }
    }
    let allowed: @Sendable () -> Bool
    var makeTransport: @Sendable (String) -> MacOSReviewedHTTP = { .trialTransport(host: $0) }

    func transport(for url: String) -> MacOSReviewedHTTP? {
        guard let parts = URLComponents(string: url), parts.scheme?.lowercased() == "https",
              let host = parts.host?.lowercased() else { return nil }
        var result = makeTransport(host)
        result.trialAuthentication = true
        return result
    }

    static let source = "(() => {\n" + MacOSReviewedRaycastDataAPI.httpPrimitives + "\n" +
        MacOSReviewedFetchInstaller.source + #"""

    HTTPHeaders.push("x-api-key", "api-key");
    function decodeFetchBytes(body) {
      return Uint8Array.from(atob(body), c => c.charCodeAt(0));
    }
    let next = 0;
    async function requestData(request, [signal]) {
      const id = ++next;
      let abort;
      try {
        return await new Promise((resolve, reject) => {
          abort = () => {
            keylane.cancelFetch(id);
            reject(signal.reason);
          };
          if (signal?.aborted) return reject(signal.reason);
          signal?.addEventListener("abort", abort, {once:true});
          if (!keylane.startFetch(id, JSON.stringify({...request, kind:"fetch", id}), text => {
            const reply = JSON.parse(text);
            if (reply.error) reject(new TypeError("Fetch failed"));
            else resolve(reply);
          })) reject(new TypeError("Fetch unavailable"));
        });
      } finally {
        signal?.removeEventListener("abort", abort);
      }
    }
    installReviewedFetch();
    })();
    """# + "\n"

    // The no-view helper has no network access. Only fetch and cancellation
    // cross this per-run socket, using the same broker as interactive views.
    func serve(_ fd: Int32) {
        defer { close(fd) }
        let broker = MacOSReviewedDataBroker(transport: nil, authorized: { false })
        broker.trialFetch = self
        defer { broker.stop() }
        var input = Data(), output = Data()
        var bytes = [UInt8](repeating: 0, count: 8192)
        while allowed() {
            if output.isEmpty, let reply = broker.take() {
                guard let data = try? JSONEncoder().encode(reply.checkedForDelivery()) else { return }
                output = data
                output.append(10)
            }
            var item = pollfd(fd: fd, events: Int16(POLLIN | (output.isEmpty ? 0 : POLLOUT)), revents: 0)
            if poll(&item, 1, 20) < 0 { if errno == EINTR { continue }; return }
            if item.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0 { return }
            if item.revents & Int16(POLLIN) != 0 {
                let count = read(fd, &bytes, bytes.count)
                guard count > 0 else { return }
                input.append(contentsOf: bytes.prefix(count))
                while let end = input.firstIndex(of: 10) {
                    guard end - input.startIndex <= 32768,
                          let command = try? JSONDecoder().decode(MacOSReviewedDataBroker.Command.self, from: input[..<end]),
                          command.kind == .fetch || command.kind == .cancel,
                          (try? broker.accept([command])) != nil else { return }
                    input.removeSubrange(...end)
                }
                if input.count > 32768 { return }
            }
            if item.revents & Int16(POLLOUT) != 0 {
                guard allowed() else { return }
                let n = output.withUnsafeBytes { write(fd, $0.baseAddress!, $0.count) }
                if n > 0 { output.removeFirst(n) }
                else if errno != EAGAIN && errno != EINTR { return }
            }
        }
    }
}
#endif

#if KEYLANE_LOCAL_STORE_TEST
import Darwin
import Foundation

// Session only. A fresh grant never revives a previously issued lease.
package final class TrialNetworkGrants: @unchecked Sendable {
    package static let shared = TrialNetworkGrants()
    private let lock = NSLock()
    private struct Grant {
        let generation: UInt64
        let hosts: Set<String>
        let id = UUID()
    }
    private var grants: [String: Grant] = [:]

    package static func validated(_ value: String) -> Set<String>? {
        let names = value.split(separator: ",", omittingEmptySubsequences: false)
        guard (1...8).contains(names.count) else { return nil }
        var hosts = Set<String>()
        for name in names {
            let host = name.trimmingCharacters(in: .whitespaces).lowercased()
            guard let destination = try? MacOSReviewedHTTP.Destination("https://" + host + "/", allowing: [host]),
                  destination.host == host else { return nil }
            hosts.insert(host)
        }
        return hosts
    }

    package func set(_ installation: StoreRuntimeBridge.Installation, domains: String) {
        lock.withLock {
            grants[installation.id] = Self.validated(domains).map { Grant(generation: installation.generation, hosts: $0) }
        }
    }
    package func clear() { lock.withLock { grants.removeAll() } }
    package func domains(_ installation: StoreRuntimeBridge.Installation) -> [String] {
        lock.withLock {
            guard let grant = grants[installation.id], grant.generation == installation.generation else { return [] }
            return grant.hosts.sorted()
        }
    }
    func lease(_ installation: StoreRuntimeBridge.Installation, mode: RaycastExtensionManifest.Mode,
               input: MacOSReviewedCommandLifecycle.Input, current: @escaping @Sendable () -> Bool) -> TrialFetch? {
        guard mode == .view || mode == .noView, input.type == .userInitiated, !input.forwarded, current(),
              let grant = lock.withLock({ grants[installation.id] }), grant.generation == installation.generation else { return nil }
        return TrialFetch(hosts: grant.hosts, allowed: { [self] in
            current() && lock.withLock { grants[installation.id]?.id == grant.id }
        })
    }
}

package struct TrialFetch: Sendable {
    static func lease(_ ticket: StoreGuestRunTicket) -> Self? {
        TrialNetworkGrants.shared.lease(ticket.installation, mode: ticket.launchContext.mode,
                                       input: ticket.launchContext.invocation, current: { ticket.isCurrent() })
    }
    let hosts: Set<String>
    let allowed: @Sendable () -> Bool
    var makeTransport: @Sendable (String) -> MacOSReviewedHTTP = { .init(hosts: [$0]) }

    func transport(for url: String) -> MacOSReviewedHTTP? {
        guard let parts = URLComponents(string: url), parts.scheme?.lowercased() == "https",
              let host = parts.host?.lowercased(), hosts.contains(host), allowed() else { return nil }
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

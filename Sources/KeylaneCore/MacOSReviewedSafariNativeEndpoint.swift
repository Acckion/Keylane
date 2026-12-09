import Foundation
import SafariServices
import Security
import os

@objc(KeylaneSafariRelayXPC)
private protocol SafariRelayXPC {
    func exchange(profile: String, payload: Data, reply: @escaping (Data?) -> Void)
}

/// The service must be registered for the signed App Group by the distribution
/// target. No unsigned, same-user-only, file, URL scheme, or TCP fallback.
package final class MacOSReviewedSafariNativeEndpoint: NSObject, NSXPCListenerDelegate {
    package struct Identity: Sendable {
        package let service: String
        package let controlService: String
        package let group: String
        let hostRequirement: String
        let extensionRequirement: String
        let relayRequirement: String

        package init?(team: String) {
            guard team.utf8.count == 10, team.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }) else { return nil }
            group = team + ".org.keylane.safari"
            service = group + ".relay"
            controlService = group + ".control"
            let anchor = "anchor apple generic and certificate leaf[subject.OU] = \"" + team + "\""
            hostRequirement = anchor + " and identifier \"org.keylane.launcher\""
            extensionRequirement = anchor + " and identifier \"org.keylane.launcher.safari\""
            relayRequirement = anchor + " and identifier \"org.keylane.launcher.safarirelay\""
        }

        package static func current(identifier: String) -> Self? {
            var running: SecCode?, code: SecStaticCode?, info: CFDictionary?
            guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
                  SecCodeCopyStaticCode(running, [], &code) == errSecSuccess, let code,
                  SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
                  let values = info as? [String: Any], values[kSecCodeInfoIdentifier as String] as? String == identifier,
                  let team = values[kSecCodeInfoTeamIdentifier as String] as? String,
                  let groups = (values[kSecCodeInfoEntitlementsDict as String] as? [String: Any])?["com.apple.security.application-groups"] as? [String],
                  let identity = Self(team: team), groups.contains(identity.group) else { return nil }
            return identity
        }
    }

    private final class Receiver: NSObject, SafariRelayXPC {
        let relay: MacOSReviewedSafariRelay
        let host: Bool
        init(relay: MacOSReviewedSafariRelay, host: Bool) { self.relay = relay; self.host = host }

        func exchange(profile: String, payload: Data, reply: @escaping (Data?) -> Void) {
            if host {
                guard profile.isEmpty, payload.count <= 1024 else { reply(nil); return }
                Task { reply(await relay.receiveHost(payload)) }
                return
            }
            guard payload.count <= 8192, let profile = UUID(uuidString: profile) else { reply(nil); return }
            Task { reply(await relay.receive(profile: profile, data: payload)) }
        }
    }

    /// XPC may call the invalidation, interruption and reply handlers on
    /// different queues. Only the first reply is allowed to tear down the link.
    private final class Completion: @unchecked Sendable {
        private let connection: NSXPCConnection
        private let completed = OSAllocatedUnfairLock(initialState: false)
        private let reply: @Sendable (Data?) -> Void

        init(connection: NSXPCConnection, reply: @escaping @Sendable (Data?) -> Void) {
            self.connection = connection
            self.reply = reply
        }

        func finish(_ response: Data?) {
            let first = completed.withLock { already in
                if already { return false }
                already = true
                return true
            }
            guard first else { return }
            connection.invalidationHandler = nil
            connection.interruptionHandler = nil
            connection.invalidate()
            reply(response.flatMap { $0.count <= 8192 ? $0 : nil })
        }
    }

    private let receiver: Receiver
    private let host: Receiver
    private let identity: Identity
    private let listeners = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: Bool]())

    package init(relay: MacOSReviewedSafariRelay, identity: Identity) {
        receiver = .init(relay: relay, host: false)
        host = .init(relay: relay, host: true)
        self.identity = identity
    }

    package func configure(_ listener: NSXPCListener, control: Bool = false) {
        let id = ObjectIdentifier(listener)
        listeners.withLock { $0[id] = control }
        listener.delegate = self
    }

    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let id = ObjectIdentifier(listener)
        guard connection.effectiveUserIdentifier == geteuid(),
              let control = listeners.withLock({ $0[id] }) else { return false }
        connection.setCodeSigningRequirement(control ? identity.hostRequirement : identity.extensionRequirement)
        connection.exportedInterface = NSXPCInterface(with: SafariRelayXPC.self)
        connection.exportedObject = control ? host : receiver
        connection.resume()
        return true
    }

    fileprivate static func send(profile: UUID, payload: Data, identity: Identity,
                                 reply: @escaping @Sendable (Data?) -> Void) {
        send(profile: profile.uuidString, payload: payload, service: identity.service, identity: identity, reply: reply)
    }

    package static func sendHost(payload: Data, identity: Identity) async -> Data? {
        guard payload.count <= 1024, !Task.isCancelled else { return nil }
        return await withCheckedContinuation { continuation in
            send(profile: "", payload: payload, service: identity.controlService, identity: identity) {
                continuation.resume(returning: $0)
            }
        }
    }

    private static func send(profile: String, payload: Data, service: String, identity: Identity,
                             reply: @escaping @Sendable (Data?) -> Void) {
        let connection = NSXPCConnection(machServiceName: service)
        connection.setCodeSigningRequirement(identity.relayRequirement)
        connection.remoteObjectInterface = NSXPCInterface(with: SafariRelayXPC.self)
        let completion = Completion(connection: connection, reply: reply)
        let finish: @Sendable (Data?) -> Void = { completion.finish($0) }
        connection.invalidationHandler = { finish(nil) }
        connection.interruptionHandler = { finish(nil) }
        connection.resume()
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ _ in finish(nil) }) as? SafariRelayXPC else {
            finish(nil)
            return
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .seconds(4)) { finish(nil) }
        proxy.exchange(profile: profile, payload: payload, reply: finish)
    }
}

/// Principal class for a separately signed Safari Web Extension. The team is
/// supplied in its signed Info.plist when packaging, not by the web message.
@objc(KeylaneSafariNativeHandler)
public final class KeylaneSafariNativeHandler: NSObject, NSExtensionRequestHandling {
    // Foundation does not annotate NSExtensionContext as Sendable. All reply
    // operations run on the main actor, and the XPC sender completes once.
    private final class Reply: @unchecked Sendable {
        private let context: NSExtensionContext
        init(_ context: NSExtensionContext) { self.context = context }

        @MainActor func send(_ response: Data?) {
            let item = NSExtensionItem()
            let message = response.flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? ["kind": "denied"]
            item.userInfo = [SFExtensionMessageKey: message]
            context.completeRequest(returningItems: [item], completionHandler: nil)
        }
    }
    static func frame(items: [Any]) -> (UUID, Data)? {
        guard items.count == 1, let item = items.first as? NSExtensionItem,
              let profile = item.userInfo?[SFExtensionProfileKey] as? UUID,
              let message = item.userInfo?[SFExtensionMessageKey] as? [String: Any],
              JSONSerialization.isValidJSONObject(message),
              let data = try? JSONSerialization.data(withJSONObject: message), data.count <= 8192 else { return nil }
        return (profile, data)
    }

    public func beginRequest(with context: NSExtensionContext) {
        let reply = Reply(context)
        let finish: @Sendable (Data?) -> Void = { response in
            Task { @MainActor in reply.send(response) }
        }
        guard let team = Bundle(for: Self.self).object(forInfoDictionaryKey: "KeylaneSafariTeamIdentifier") as? String,
              let identity = MacOSReviewedSafariNativeEndpoint.Identity(team: team),
              MacOSReviewedSafariNativeEndpoint.Identity.current(identifier: "org.keylane.launcher.safari")?.group == identity.group,
              let (profile, payload) = Self.frame(items: context.inputItems) else { finish(nil); return }
        MacOSReviewedSafariNativeEndpoint.send(profile: profile, payload: payload, identity: identity, reply: finish)
    }
}

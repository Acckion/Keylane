import Foundation
import SafariServices
import os

@objc(KeylaneSafariRelayXPC)
private protocol SafariRelayXPC {
    func exchange(profile: String, payload: Data, reply: @escaping (Data?) -> Void)
}

/// The service must be registered for the signed App Group by the distribution
/// target. No unsigned, same-user-only, file, URL scheme, or TCP fallback.
package final class MacOSReviewedSafariNativeEndpoint: NSObject, NSXPCListenerDelegate {
    package struct Identity {
        package let service: String
        let hostRequirement: String
        let extensionRequirement: String

        package init?(team: String) {
            guard team.utf8.count == 10, team.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }) else { return nil }
            service = team + ".org.keylane.safari.relay"
            let anchor = "anchor apple generic and certificate leaf[subject.OU] = \"" + team + "\""
            hostRequirement = anchor + " and identifier \"org.keylane.launcher\""
            extensionRequirement = anchor + " and identifier \"org.keylane.launcher.safari\""
        }
    }

    private final class Receiver: NSObject, SafariRelayXPC {
        let relay: MacOSReviewedSafariRelay
        init(relay: MacOSReviewedSafariRelay) { self.relay = relay }

        func exchange(profile: String, payload: Data, reply: @escaping (Data?) -> Void) {
            guard payload.count <= 8192, let profile = UUID(uuidString: profile) else { reply(nil); return }
            Task { reply(await relay.receive(profile: profile, data: payload)) }
        }
    }

    private let receiver: Receiver
    private let identity: Identity

    package init(relay: MacOSReviewedSafariRelay, identity: Identity) {
        receiver = .init(relay: relay)
        self.identity = identity
    }

    package func configure(_ listener: NSXPCListener) {
        listener.delegate = self
    }

    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier == geteuid() else { return false }
        connection.setCodeSigningRequirement(identity.extensionRequirement)
        connection.exportedInterface = NSXPCInterface(with: SafariRelayXPC.self)
        connection.exportedObject = receiver
        connection.resume()
        return true
    }

    fileprivate static func send(profile: UUID, payload: Data, identity: Identity,
                                 reply: @escaping @Sendable (Data?) -> Void) {
        let connection = NSXPCConnection(machServiceName: identity.service)
        connection.setCodeSigningRequirement(identity.hostRequirement)
        connection.remoteObjectInterface = NSXPCInterface(with: SafariRelayXPC.self)
        let completed = OSAllocatedUnfairLock(initialState: false)
        let finish: @Sendable (Data?) -> Void = { response in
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
        connection.invalidationHandler = { finish(nil) }
        connection.interruptionHandler = { finish(nil) }
        connection.resume()
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ _ in finish(nil) }) as? SafariRelayXPC else {
            finish(nil)
            return
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .seconds(3)) { finish(nil) }
        proxy.exchange(profile: profile.uuidString, payload: payload, reply: finish)
    }
}

/// Principal class for a separately signed Safari Web Extension. The team is
/// supplied in its signed Info.plist when packaging, not by the web message.
@objc(KeylaneSafariNativeHandler)
public final class KeylaneSafariNativeHandler: NSObject, NSExtensionRequestHandling {
    static func frame(items: [Any]) -> (UUID, Data)? {
        guard items.count == 1, let item = items.first as? NSExtensionItem,
              let profile = item.userInfo?[SFExtensionProfileKey] as? UUID,
              let message = item.userInfo?[SFExtensionMessageKey] as? [String: Any],
              JSONSerialization.isValidJSONObject(message),
              let data = try? JSONSerialization.data(withJSONObject: message), data.count <= 8192 else { return nil }
        return (profile, data)
    }

    public func beginRequest(with context: NSExtensionContext) {
        let finish: @Sendable (Data?) -> Void = { response in
            let item = NSExtensionItem()
            let message = response.flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? ["kind": "denied"]
            item.userInfo = [SFExtensionMessageKey: message]
            context.completeRequest(returningItems: [item], completionHandler: nil)
        }
        guard let team = Bundle(for: Self.self).object(forInfoDictionaryKey: "KeylaneSafariTeamIdentifier") as? String,
              let identity = MacOSReviewedSafariNativeEndpoint.Identity(team: team),
              let (profile, payload) = Self.frame(items: context.inputItems) else { finish(nil); return }
        MacOSReviewedSafariNativeEndpoint.send(profile: profile, payload: payload, identity: identity, reply: finish)
    }
}

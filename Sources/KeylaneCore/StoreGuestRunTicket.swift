import Foundation
import Darwin
import os


/// App-issued proof for exactly one launch. Guest inputs cannot create one.
/// The underlying broker lease is checked independently of one-time consumption.
public final class StoreGuestRunTicket: Sendable {
    public let id: UUID
    public let profileID: UUID
    public let installation: StoreRuntimeBridge.Installation
    public let receipt: StoreRuntimeBridge.Receipt
    public let commandID: String
    public let capabilities: Set<String>
    public let launchContext: StoreGuestLaunchContext

    private let liveLease: @Sendable () -> Bool
    private let macOSLease: OSAllocatedUnfairLock<Bool>?
    private let claim = OSAllocatedUnfairLock(initialState: false)
    @MainActor private var feedbackEnded = false
    @MainActor private var feedbackCleanup: ((Bool) -> Void)?

    // The native host retires this callback on completion or before asynchronous
    // revocation. This cannot grant or schedule guest effects.
    @MainActor package func observeFeedbackEnd(_ cleanup: @escaping (Bool) -> Void) throws {
        guard !feedbackEnded else { throw RaycastStoreToastState.Failure.denied }
        feedbackCleanup = cleanup
    }

    @MainActor func endFeedback(keepFinalPresentation: Bool) {
        feedbackEnded = true
        let cleanup = feedbackCleanup
        feedbackCleanup = nil
        cleanup?(keepFinalPresentation)
    }

    init(id: UUID, profileID: UUID, installation: StoreRuntimeBridge.Installation, receipt: StoreRuntimeBridge.Receipt,
         commandID: String, capabilities: Set<String>, launchContext: StoreGuestLaunchContext,
         macOSLease: OSAllocatedUnfairLock<Bool>? = nil, liveLease: @escaping @Sendable () -> Bool) {
        self.id = id; self.profileID = profileID; self.installation = installation; self.receipt = receipt
        self.commandID = commandID; self.capabilities = capabilities; self.launchContext = launchContext
        self.liveLease = liveLease
        self.macOSLease = macOSLease
    }

    /// Both before and just after claiming, check the live lease. Only the
    /// driver consumes; the broker also checks the live lease on every effect.
    @discardableResult public func consumeForStart() -> Bool {
        guard liveLease() else { return false }
        let acquired = claim.withLock { used in
            guard !used else { return false }
            used = true
            return true
        }
        return acquired && liveLease()
    }

    public func allowsEffect(_ capability: String) -> Bool {
        claim.withLock { $0 } && capabilities.contains(capability) && liveLease()
    }

    // Serialize setup with revocation so a stale launch cannot recreate an uninstalled directory.
    func prepareInstallationPaths(storage: MacOSReviewedRaycastStorage?, support: [String: Data]? = nil) throws {
        guard let directories = storage?.directories(for: self) else { return }
        guard claim.withLock({ $0 }), let macOSLease else { throw MacOSExtensionRunAdmission.Failure.retired }
        try macOSLease.withLock { current in
            guard current, !Task.isCancelled else { throw MacOSExtensionRunAdmission.Failure.retired }
            try directories.prepare(
                assets: capabilities.contains(MacOSReviewedRaycastAssets.capability) ? (launchContext.installationAssets ?? launchContext.packagedAssets) : nil,
                support: capabilities.contains(MacOSReviewedRaycastAssets.supportCapability) ? support : nil)
        }
    }

    @MainActor func commitMacOSEffects(_ required: Set<String>, _ body: () throws -> Void) throws {
        guard claim.withLock({ $0 }), required.isSubset(of: capabilities),
              let macOSLease else { throw MacOSExtensionRunAdmission.Failure.retired }
        try macOSLease.withLock { current in
            guard current, !Task.isCancelled else { throw MacOSExtensionRunAdmission.Failure.retired }
            try body()
        }
    }

    enum TimerWriteResult: Equatable { case sent, retry, retired, failed }

    // Timer frames are bounded by PIPE_BUF and submitted with exactly one
    // nonblocking write, using ticket-then-process lock order. No liveness
    // or permission callback runs under either lock.
    static func classifyTimerWrite(count: Int, expected: Int, error: Int32) -> TimerWriteResult {
        if count == expected { return .sent }
        if count < 0 && (error == EAGAIN || error == EINTR) { return .retry }
        return .failed
    }
    func writeTimerFrame(fd: Int32, bytes: Data, process: MacOSOwnedHelperProcess,
                         deadline: ContinuousClock.Instant) -> TimerWriteResult {
        guard claim.withLock({ $0 }), capabilities.contains(MacOSNoViewCapabilities.timers),
              let macOSLease, !bytes.isEmpty, bytes.last == 10 else { return .retired }
        let flags = fcntl(fd, F_GETFL), bound = fpathconf(fd, _PC_PIPE_BUF)
        guard flags >= 0, flags & O_NONBLOCK != 0, bound > 0, bytes.count <= bound else { return .failed }
        return macOSLease.withLock { current in
            guard current else { return .retired }
            return process.writeTimerIfActive(fd: fd, bytes: bytes, deadline: deadline)
        }
    }

    // Duplex control replies use one PIPE_BUF-bounded write while the authorized lease is held.
    func writeDuplexFrame(fd: Int32, bytes: Data, capability: String, process: MacOSOwnedHelperProcess,
                          deadline: ContinuousClock.Instant) -> TimerWriteResult {
        guard claim.withLock({ $0 }), capabilities.contains(capability), let macOSLease,
              !bytes.isEmpty, bytes.last == 10 else { return .retired }
        let flags = fcntl(fd, F_GETFL), bound = fpathconf(fd, _PC_PIPE_BUF)
        guard flags >= 0, flags & O_NONBLOCK != 0, bound > 0, bytes.count <= bound else { return .failed }
        return macOSLease.withLock { current in
            guard current else { return .retired }
            return process.writeTimerIfActive(fd: fd, bytes: bytes, deadline: deadline)
        }
    }

    // Access to this state is exclusively under macOSLease, which also owns
    // run retirement. No broker callback or broker lock is used under it.
    private final class PublicationState: @unchecked Sendable {
        let identity = UUID()
        var next: UInt64 = 0
        var active: [Int: UInt64] = [:]
    }
    private let publication = PublicationState()
    struct BufferedHTTPProof: Sendable {
        fileprivate let ticket: UUID
        fileprivate let request: Int
        fileprivate let generation: UInt64
        fileprivate let required: Set<String>
    }

    // Internal seam only. The caller must derive the method and header flag
    // from the broker-validated command, never from guest claims about grants.
    func beginBufferedHTTP(request: Int, http: MacOSReviewedHTTP.Request) -> BufferedHTTPProof? {
        guard MacOSReviewedHTTP.readMethods.contains(http.method) || MacOSReviewedHTTP.writeMethods.contains(http.method) else { return nil }
        guard request > 0, claim.withLock({ $0 }), let lease = macOSLease else { return nil }
        var required: Set<String> = [http.writes ? MacOSReviewedHTTP.writeCapability : MacOSReviewedHTTP.capability]
        if http.authenticated { required.insert(MacOSReviewedHTTP.authenticationCapability) }
        guard required.isSubset(of: capabilities) else { return nil }
        let proofRequirements = required
        return lease.withLock { current in
            guard current, publication.active.count < 8, publication.active[request] == nil,
                  publication.next < UInt64.max else { return nil }
            publication.next += 1
            publication.active[request] = publication.next
            return BufferedHTTPProof(ticket: publication.identity, request: request, generation: publication.next, required: proofRequirements)
        }
    }

    func matchesBufferedHTTP(_ proof: BufferedHTTPProof, request: Int) -> Bool {
        proof.ticket == publication.identity && proof.request == request
    }

    func cancelBufferedHTTP(_ proof: BufferedHTTPProof) {
        guard proof.ticket == publication.identity, let lease = macOSLease else { return }
        lease.withLock { _ in
            if publication.active[proof.request] == proof.generation { publication.active.removeValue(forKey: proof.request) }
        }
    }

    // Final E must be a canonical prevalidated frame; only one bounded write
    // is performed, under the same lock that owns cancellation and retirement.
    func writeBufferedHTTPFinal(_ proof: BufferedHTTPProof, fd: Int32, bytes: Data,
                                process: MacOSOwnedHelperProcess, deadline: ContinuousClock.Instant) -> TimerWriteResult {
        guard proof.ticket == publication.identity, claim.withLock({ $0 }), proof.required.isSubset(of: capabilities),
              let lease = macOSLease, !bytes.isEmpty, bytes.last == 10 else { return .retired }
        let flags = fcntl(fd, F_GETFL), bound = fpathconf(fd, _PC_PIPE_BUF)
        guard flags >= 0, flags & O_NONBLOCK != 0, bound > 0, bytes.count <= bound else { return .failed }
        return lease.withLock { current in
            guard current, publication.active[proof.request] == proof.generation else { return .retired }
            let result = process.writeTimerIfActive(fd: fd, bytes: bytes, deadline: deadline)
            if result == .sent { publication.active.removeValue(forKey: proof.request) }
            return result
        }
    }

    public func isCurrent() -> Bool { liveLease() }
}

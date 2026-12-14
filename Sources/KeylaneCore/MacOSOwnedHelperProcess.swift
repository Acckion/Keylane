import Darwin
import Foundation

/// Bounded pipe transport and stop supervision for signed native helpers.
final class MacOSOwnedHelperProcess: @unchecked Sendable {
    enum Failure: Error { case transport, failed }
    enum FrameStep { case send(Data), guardedDuplexFinal(Data, StoreGuestRunTicket.BufferedHTTPProof), guardedTimer(Data, StoreGuestRunTicket), wait, finish }
    struct Duplex {
        let ticket: StoreGuestRunTicket
        let capability: String
        let receive: (Data) throws -> FrameStep
        let poll: () throws -> FrameStep
    }

    #if DEBUG
    var beforeGuardedWrite: (() -> Void)?
    var fragmentReady: (() -> Bool)?
    var beforeGuardedPoll: ((Int32, Int32) -> Void)?
    #endif
    #if KEYLANE_LOCAL_STORE_TEST
    var trialFetch: TrialFetch?
    var viewFetchEnabled = false
    var processLease: (@Sendable () -> Bool)?
    #endif
    private let lock = NSLock()
    private var cancelled = false
    private var cancellationFailure: (any Error)?
    func cancel(reporting failure: (any Error)? = nil) {
        lock.withLock {
            if !cancelled { cancellationFailure = failure }
            cancelled = true
        }
    }
    private var isCancelled: Bool { lock.withLock { cancelled } }
    // Only called while the ticket lease is held. Lock order is ticket then
    // process, matching effect-commit callbacks which may cancel this process.
    // The sole syscall is one prevalidated nonblocking bounded pipe write.
    func writeTimerIfActive(fd: Int32, bytes: Data, deadline: ContinuousClock.Instant) -> StoreGuestRunTicket.TimerWriteResult {
        lock.withLock {
            guard !cancelled, ContinuousClock.now < deadline else { return .retired }
            let count = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, $0.count) }
            return StoreGuestRunTicket.classifyTimerWrite(count: count, expected: bytes.count, error: errno)
        }
    }
    func run(helper: URL, input: Data, timeout: Duration, outputLimit: Int, ownership: Int32? = nil, frameInputLimit: Int = 4096,
             arguments: [String] = [], didStart: (@Sendable (pid_t) -> Void)? = nil, nextFrame: ((Data) throws -> FrameStep)? = nil,
             pollFrame: (() throws -> FrameStep)? = nil, duplex: Duplex? = nil) throws -> Data {
        guard duplex == nil || (nextFrame == nil && pollFrame == nil && input.count <= frameInputLimit &&
              input.last == 10 && !input.dropLast().contains(10)) else { throw Failure.transport }
        guard !input.isEmpty else { throw Failure.transport }
        if isCancelled { throw lock.withLock { cancellationFailure } ?? CancellationError() }
        func pipePair() throws -> [Int32] {
            var pair: [Int32] = [0,0]
            guard pipe(&pair) == 0 else { throw Failure.transport }
            for fd in pair { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
            return pair
        }
        var descriptors = Set<Int32>()
        defer { for fd in descriptors { close(fd) } }
        func makePipe() throws -> [Int32] { let p = try pipePair(); descriptors.formUnion(p); return p }
        func release(_ fd: Int32) { if descriptors.remove(fd) != nil { close(fd) } }
        let incoming = try makePipe(), outgoing = try makePipe(), diagnostics = try makePipe(), lifetime = try makePipe()
        guard fcntl(incoming[1], F_SETNOSIGPIPE, 1) == 0 else { throw Failure.transport }
        var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw Failure.transport }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attributes) == 0 else { throw Failure.transport }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP)) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0 else { throw Failure.transport }
        var mappings: [(Int32, Int32)] = [(incoming[0], 0), (outgoing[1], 1), (diagnostics[1], 2), (lifetime[0], 3)]
        if let ownership {
            // Duplicate above all destination FDs before installing any mapping.
            let inherited = fcntl(ownership, F_DUPFD_CLOEXEC, 5)
            guard inherited >= 0 else { throw Failure.transport }
            descriptors.insert(inherited)
            mappings.append((inherited, 4))
        }
        var environment = [strdup("PATH=/usr/bin:/bin")]
        defer { for item in environment { free(item) } }
        #if KEYLANE_LOCAL_STORE_TEST
        var guestFDs = [Int32]()
        func channel(_ target: Int32, _ name: String) throws -> Int32 {
            var pair: [Int32] = [-1,-1]
            guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw Failure.transport }
            descriptors.formUnion(pair)
            for fd in pair {
                guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETNOSIGPIPE, 1) == 0 else { throw Failure.transport }
            }
            let host = pair[0]
            guard fcntl(host, F_SETFL, O_NONBLOCK) == 0 else { throw Failure.transport }
            descriptors.remove(host)
            guestFDs.append(pair[1])
            mappings.append((pair[1], target))
            environment.append(strdup("KEYLANE_TRIAL_\(name)_FD=\(target)"))
            return host
        }
        if viewFetchEnabled { environment.append(strdup("KEYLANE_TRIAL_VIEW_FETCH=1")) }
        if let trialFetch, trialFetch.allowed() {
            let host = try channel(6, "FETCH")
            DispatchQueue.global(qos: .utility).async { trialFetch.serve(host) }
        }
        var processChannel: (Int32, @Sendable () -> Bool)?
        if let lease = processLease, lease() {
            let host = try channel(5, "PROCESS")
            descriptors.insert(host)
            processChannel = (host, lease)
        }
        #endif
        environment.append(nil)
        for (source, target) in mappings {
            guard posix_spawn_file_actions_adddup2(&actions, source, target) == 0 else { throw Failure.transport }
        }
        let argv = ([helper.path] + arguments).map { strdup($0) } + [nil]
        defer { for item in argv { free(item) } }
        var pid: pid_t = 0
        let error = argv.withUnsafeBufferPointer { a in environment.withUnsafeBufferPointer { e in
            posix_spawn(&pid,helper.path,&actions,&attributes,a.baseAddress!,e.baseAddress!)
        } }
        guard error == 0, pid > 0 else { throw Failure.transport }
        #if KEYLANE_LOCAL_STORE_TEST
        if let (host, lease) = processChannel {
            descriptors.remove(host)
            DispatchQueue.global(qos: .utility).async { [pid] in
                TrialProcessSession(helper: pid, allowed: { [weak self] in lease() && self?.isCancelled == false }).serve(host)
            }
        }
        for fd in guestFDs { release(fd) }
        #endif
        didStart?(pid)
        release(incoming[0]); release(outgoing[1]); release(diagnostics[1]); release(lifetime[0])
        for fd in [incoming[1],outgoing[0],diagnostics[0]] { _ = fcntl(fd,F_SETFL,O_NONBLOCK) }
        var position = 0, output = Data(), diagnosticBytes = 0
        var pending: Data? = input
        var pendingTicket: StoreGuestRunTicket?
        var pendingProof: StoreGuestRunTicket.BufferedHTTPProof?
        var awaitingReply = false
        var waitingForInput = false
        var frameFailure: (any Error)?
        var inputOpen = true, outputOpen = true, errorOpen = true
        var exited = false, bad = false, stoppedAt: ContinuousClock.Instant?
        func advance(_ step: FrameStep) throws {
            switch step {
            case .send(let data):
                guard pending == nil, !data.isEmpty, data.count <= frameInputLimit, data.last == 10,
                      (duplex == nil || !data.dropLast().contains(10)) else { throw Failure.transport }
                pending = data
                pendingTicket = nil
                position = 0
                waitingForInput = false
            case .guardedDuplexFinal(let data, let proof):
                guard duplex != nil, pending == nil, !data.isEmpty, data.count <= frameInputLimit,
                      data.last == 10, !data.dropLast().contains(10) else { throw Failure.transport }
                pending = data; pendingProof = proof; pendingTicket = nil
                position = 0; waitingForInput = false
            case .guardedTimer(let data, let ticket):
                guard duplex == nil, !data.isEmpty, data.count <= frameInputLimit, data.last == 10 else { throw Failure.transport }
                pending = data; pendingTicket = ticket; position = 0; waitingForInput = false
            case .wait:
                guard pollFrame != nil || duplex != nil else { throw Failure.transport }
                waitingForInput = true
            case .finish:
                guard duplex == nil || pending == nil else { throw Failure.transport }
                waitingForInput = false
                release(incoming[1])
                inputOpen = false
            }
        }
        let deadline = ContinuousClock.now + timeout
        // This loop owns the PID until waitpid. Cancellation only sets a flag,
        // so no other thread can reap a child then signal a recycled PID.
        while !exited || outputOpen || errorOpen {
            if isCancelled || bad || ContinuousClock.now >= deadline {
                if stoppedAt == nil { release(lifetime[1]); stoppedAt = .now }
                if !exited, stoppedAt!.duration(to: .now) > .seconds(1) { kill(-pid,SIGKILL) }
            }
            if waitingForInput, let pollFrame, stoppedAt == nil {
                do { try advance(pollFrame()) }
                catch { frameFailure = error; bad = true }
            }
            var status = siginfo_t()
            let observed = waitid(P_PID,id_t(pid),&status,WEXITED | WNOHANG | WNOWAIT)
            if observed == 0 && status.si_pid == pid && !exited {
                exited = true
                // The leader is still unreaped, pinning this owned group ID.
                // Also stop a fixed compiler if the helper crashed mid-build.
                kill(-pid,SIGKILL)
            }
            if observed != 0 && errno != EINTR {
                let waitError = errno
                release(lifetime[1])
                if waitError == ECHILD { throw Failure.transport }
                bad = true
            }
            if let duplex, pending == nil, inputOpen, stoppedAt == nil, !bad, !exited {
                if !duplex.ticket.allowsEffect(duplex.capability) { frameFailure = MacOSExtensionRunAdmission.Failure.retired; bad = true }
                else { do { try advance(duplex.poll()) } catch { frameFailure = error; bad = true } }
            }
            var polls = [pollfd(fd: inputOpen && pending != nil && stoppedAt == nil && !bad ? incoming[1] : -1,events: Int16(POLLOUT),revents:0),
                         pollfd(fd: outputOpen ? outgoing[0] : -1,events:Int16(POLLIN),revents:0),
                         pollfd(fd: errorOpen ? diagnostics[0] : -1,events:Int16(POLLIN),revents:0)]
            #if DEBUG
            if pendingProof != nil { beforeGuardedPoll?(incoming[1], outgoing[0]) }
            #endif
            _ = Darwin.poll(&polls,nfds_t(polls.count),50)
            // Only guarded final frames read already-available guest bytes first.
            // An incomplete line remains buffered and does not delay this write.
            func readReady(_ index: Int) {
                let fd = polls[index].fd
                var buffer = [UInt8](repeating:0,count:65536)
                let count = Darwin.read(fd,&buffer,buffer.count)
                if count > 0 {
                    if index == 1 {
                        guard count <= outputLimit - output.count else { bad = true; return }
                        output.append(contentsOf: buffer.prefix(count))
                        if let duplex, !bad, !isCancelled, stoppedAt == nil {
                            while let newline = output.firstIndex(of: 10), !bad {
                                // A prior callback can cancel this process with the ticket still current.
                                guard !isCancelled, ContinuousClock.now < deadline else { break }
                                guard inputOpen, duplex.ticket.allowsEffect(duplex.capability) else { frameFailure = MacOSExtensionRunAdmission.Failure.retired; bad = true; break }
                                let reply = Data(output[...newline]); output.removeSubrange(...newline)
                                do { try advance(duplex.receive(reply)) }
                                catch { frameFailure = error; bad = true }
                            }
                        } else if let nextFrame, let newline = output.firstIndex(of: 10), !bad, !isCancelled, stoppedAt == nil {
                            guard awaitingReply, newline == output.index(before: output.endIndex) else {
                                bad = true; return
                            }
                            awaitingReply = false
                            do {
                                let reply = Data(output[..<newline])
                                output.removeAll(keepingCapacity: true)
                                try advance(nextFrame(reply))
                            } catch {
                                frameFailure = error
                                bad = true
                            }
                        }
                    } else { diagnosticBytes += count; if diagnosticBytes > 4096 { bad = true } }
                } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
                    release(fd); if index == 1 { outputOpen = false } else { errorOpen = false }
                }
            }
            if pendingProof != nil, polls[1].revents & Int16(POLLIN) != 0 {
                readReady(1)
                polls[1].revents = 0
            }
            if inputOpen, let bytes = pending, stoppedAt == nil, !bad, polls[0].revents != 0 {
                if let duplex {
                    #if DEBUG
                    if pendingProof != nil { beforeGuardedWrite?() }
                    #endif
                    let result = pendingProof.map { duplex.ticket.writeBufferedHTTPFinal($0, fd: incoming[1], bytes: bytes, process: self, deadline: deadline) } ?? duplex.ticket.writeDuplexFrame(fd: incoming[1], bytes: bytes, capability: duplex.capability, process: self, deadline: deadline)
                    switch result {
                    case .sent: position = bytes.count
                    case .retry: break
                    case .retired: frameFailure = MacOSExtensionRunAdmission.Failure.retired; bad = true; position = bytes.count
                    case .failed: frameFailure = Failure.transport; bad = true; position = bytes.count
                    }
                } else if let ticket = pendingTicket {
                    switch ticket.writeTimerFrame(fd: incoming[1], bytes: bytes, process: self, deadline: deadline) {
                    case .sent: position = bytes.count
                    case .retry: break
                    case .retired: frameFailure = MacOSExtensionRunAdmission.Failure.retired; bad = true; position = bytes.count
                    case .failed: frameFailure = Failure.transport; bad = true; position = bytes.count
                    }
                } else {
                    let count = bytes.withUnsafeBytes { buffer in
                        Darwin.write(incoming[1], buffer.baseAddress!.advanced(by: position), min(65536, bytes.count - position))
                    }
                    if count > 0 { position += count }
                    else if count < 0 && errno != EAGAIN && errno != EINTR { bad = true; position = bytes.count }
                }
                if position == bytes.count {
                    pending = nil; pendingTicket = nil; pendingProof = nil
                    if (nextFrame == nil && duplex == nil) || bad {
                        release(incoming[1]); inputOpen = false
                    } else {
                        awaitingReply = true
                    }
                }
            }
            for index in 1...2 where polls[index].revents != 0 { readReady(index) }
        }
        var status: Int32 = 0
        while waitpid(pid,&status,0) < 0 { if errno != EINTR { throw Failure.transport } }
        if isCancelled { throw lock.withLock { cancellationFailure } ?? CancellationError() }
        if let frameFailure { throw frameFailure }
        guard !bad, stoppedAt == nil, status == 0,
              (nextFrame == nil && duplex == nil) || (!inputOpen && output.isEmpty && (duplex != nil || !awaitingReply)) else { throw Failure.failed }
        return output
    }
}

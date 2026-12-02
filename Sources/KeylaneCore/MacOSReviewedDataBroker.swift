import Foundation

/// One bounded asynchronous mailbox for a supervised view. Command-origin
/// grants and the active ticket are checked again before network I/O.
final class MacOSReviewedDataBroker: @unchecked Sendable {
    struct Command: Decodable, Equatable, Sendable {
        enum Kind: String, Decodable, Sendable { case fetch, cancel, desktop, interaction }
        let kind: Kind
        let id: Int
        let url: String?
        let method: String?
        let headers: [String: String]?
        let body: Data?
        let redirect: String?
    }

    struct Reply: Encodable, Sendable {
        let id: Int
        var status: Int?
        var headers: [String: String]?
        var body: Data?
        var url: String?
        var error: String?
    }

    private let lock = NSLock()
    private var tasks: [Int: Task<Void, Never>] = [:]
    private var completed: [Reply] = []
    private var lastID = 0
    private var closed = false
    private let authorized: @Sendable () -> Bool
    private let authenticationAuthorized: @Sendable () -> Bool
    private let writeAuthorized: @Sendable () -> Bool
    private let fileAuthorized: @Sendable () -> Bool
    private let transport: MacOSReviewedHTTP?

    init(transport: MacOSReviewedHTTP?, fileAuthorized: @escaping @Sendable () -> Bool = { false },
         writeAuthorized: @escaping @Sendable () -> Bool = { false },
         authenticationAuthorized: @escaping @Sendable () -> Bool = { false },
         authorized: @escaping @Sendable () -> Bool) {
        self.transport = transport
        self.authorized = authorized
        self.fileAuthorized = fileAuthorized
        self.writeAuthorized = writeAuthorized
        self.authenticationAuthorized = authenticationAuthorized
    }

    func validate(_ commands: [Command]) throws {
        guard !commands.isEmpty else { return }
        try lock.withLock {
            guard !closed, commands.count <= 8 else { throw MacOSReviewedViewSession.Failure.invalidReply }
            var issued = lastID
            var occupied = Set(tasks.keys).union(completed.map(\.id))
            for command in commands {
                guard (1...64).contains(command.id) else { throw MacOSReviewedViewSession.Failure.invalidReply }
                if command.kind != .fetch, command.body != nil || command.redirect != nil {
                    throw MacOSReviewedViewSession.Failure.invalidReply
                }
                switch command.kind {
                case .cancel:
                    guard command.id <= issued, command.url == nil, command.method == nil, command.headers == nil else {
                        throw MacOSReviewedViewSession.Failure.invalidReply
                    }
                    occupied.remove(command.id)
                case .interaction:
                    guard command.id > issued, occupied.count < 8, command.headers == nil,
                          MacOSReviewedDesktopAction.Interaction(method: command.method, payload: command.url) != nil
                    else { throw MacOSReviewedViewSession.Failure.invalidReply }
                    occupied.insert(command.id)
                    issued = command.id
                case .desktop:
                    guard command.id > issued, occupied.count < 8, command.headers == nil,
                          let query = command.method.flatMap(MacOSReviewedDesktopAction.Query.init(rawValue:)),
                          (!query.requiresFile || command.url != nil), (query.acceptsFile || command.url == nil),
                          command.url.map(MacOSReviewedFileSelection.isToken) ?? true else {
                        throw MacOSReviewedViewSession.Failure.invalidReply
                    }
                    occupied.insert(command.id)
                    issued = command.id
                case .fetch:
                    guard command.id > issued, let url = command.url, url.utf8.count <= 2048,
                          let method = command.method, method.count <= 8,
                          let headers = command.headers, headers.count <= MacOSReviewedHTTP.requestHeaderLimit,
                      (command.body?.count ?? 0) <= MacOSReviewedHTTP.requestBodyLimit,
                          headers.allSatisfy({ $0.key.utf8.count <= 32 && $0.value.utf8.count <= 512 }),
                          occupied.count < 8 else { throw MacOSReviewedViewSession.Failure.invalidReply }
                    occupied.insert(command.id)
                    issued = command.id
                }
            }
        }
    }

    func accept(_ commands: [Command],
                interaction: (Command) -> (@Sendable () async -> Reply)? = { _ in nil },
                fileRead: (Command) -> (@Sendable () -> Data?)? = { _ in nil }, desktop: (Command) -> Reply = { .init(id: $0.id, error: "denied") }) throws {
        try validate(commands)
        for command in commands {
            switch command.kind {
            case .cancel:
                lock.withLock {
                    tasks.removeValue(forKey: command.id)?.cancel()
                    completed.removeAll { $0.id == command.id }
                }
            case .interaction:
                let perform = interaction(command)
                try lock.withLock {
                    guard !closed, command.id > lastID, tasks.count + completed.count < 8
                    else { throw MacOSReviewedViewSession.Failure.invalidReply }
                    lastID = command.id
                    if let perform {
                        tasks[command.id] = Task { [weak self] in
                            guard !Task.isCancelled else { return }
                            let reply = await perform()
                            guard !Task.isCancelled else { return }
                            self?.complete(reply)
                        }
                    } else { completed.append(.init(id: command.id, error: "denied")) }
                }
            case .desktop:
                let read = command.method == "readFile" ? fileRead(command) : nil
                let reply = read == nil ? desktop(command) : nil
                try lock.withLock {
                    guard !closed, command.id > lastID, tasks.count + completed.count < 8
                    else { throw MacOSReviewedViewSession.Failure.invalidReply }
                    lastID = command.id
                    if let reply { completed.append(reply) }
                    if let read {
                        tasks[command.id] = Task.detached(priority: .utility) { [weak self, fileAuthorized] in
                            guard !Task.isCancelled else { return }
                            let data = fileAuthorized() ? read() : nil
                            guard !Task.isCancelled else { return }
                            let result: Reply
                            if fileAuthorized(), let data {
                                result = .init(id: command.id, status: 200, headers: [:], body: data, url: "desktop")
                            } else {
                                result = .init(id: command.id, error: "unavailable")
                            }
                            self?.complete(result)
                        }
                    }
                }
            case .fetch:
                guard let url = command.url, url.utf8.count <= 2048,
                      let method = command.method, method.count <= 8,
                      let headers = command.headers, headers.count <= MacOSReviewedHTTP.requestHeaderLimit,
                      (command.body?.count ?? 0) <= MacOSReviewedHTTP.requestBodyLimit,
                      headers.allSatisfy({ $0.key.utf8.count <= 32 && $0.value.utf8.count <= 512 })
                else { throw MacOSReviewedViewSession.Failure.invalidReply }
                try lock.withLock {
                    guard !closed, command.id > lastID,
                          tasks.count + completed.count < 8 else { throw MacOSReviewedViewSession.Failure.invalidReply }
                    lastID = command.id
                    guard tasks.count < 4, let transport else {
                        completed.append(.init(id: command.id, error: transport == nil ? "denied" : "limit"))
                        return
                    }
                    let request = MacOSReviewedHTTP.Request(url: url, method: method, headers: headers, body: command.body, redirect: command.redirect)
                    let methodAuthorized = request.writes ? writeAuthorized : authorized
                    let authenticationAuthorized = self.authenticationAuthorized
                    let permitted: @Sendable () -> Bool = {
                        methodAuthorized() && (!request.authenticated || authenticationAuthorized())
                    }
                    tasks[command.id] = Task.detached(priority: .utility) { [weak self, permitted] in
                        let result: Reply
                        do {
                            try Task.checkCancellation()
                            guard permitted() else { throw MacOSReviewedHTTP.Failure.denied }
                            let value = try await transport.fetch(request, allowAuthentication: request.authenticated, authorized: permitted)
                            try Task.checkCancellation()
                            guard permitted() else { throw MacOSReviewedHTTP.Failure.denied }
                            result = .init(id: command.id, status: value.status, headers: value.headers, body: value.body, url: value.url)
                        } catch is CancellationError { return }
                        catch {
                            result = .init(id: command.id, error: (error as? MacOSReviewedHTTP.Failure)?.rawValue ?? "unavailable")
                        }
                        self?.complete(result)
                    }
                }
            }
        }
    }

    private func complete(_ reply: Reply) {
        lock.withLock {
            guard !closed, tasks.removeValue(forKey: reply.id) != nil else { return }
            completed.append(reply)
        }
    }

    func take() -> Reply? {
        lock.withLock { completed.isEmpty ? nil : completed.removeFirst() }
    }

    func stop() {
        lock.withLock {
            closed = true
            for task in tasks.values { task.cancel() }
            tasks.removeAll()
            completed.removeAll()
        }
    }
}

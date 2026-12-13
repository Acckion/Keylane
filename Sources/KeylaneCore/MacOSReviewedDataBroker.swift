import Foundation

/// One bounded asynchronous mailbox for a supervised view. Command-origin
/// grants and the active ticket are checked again before network I/O.
final class MacOSReviewedDataBroker: @unchecked Sendable {
    struct Command: Decodable, Equatable, Sendable {
        enum Kind: String, Decodable, Sendable { case fetch, cancel, desktop, interaction, streamOpen, streamRead, streamClose, sqlite, aiAsk, socket, localName, unixHTTP }
        let kind: Kind
        let id: Int
        let url: String?
        let method: String?
        let headers: [String: String]?
        let body: Data?
        let redirect: String?
        let stream: Int?
        let statement: String?
        var prompt: String? = nil
        var modelSelector: String? = nil
        var socketPath: String? = nil
        var socket: MacOSReviewedSockets.Packet? = nil
    }

    struct Reply: Encodable, Sendable {
        let id: Int
        var status: Int?
        var headers: [String: String]?
        var body: Data?
        var url: String?
        var error: String?
        var sqlite: SQLitePayload? = nil
        var publication: (@Sendable () -> Bool)? = nil

        private enum CodingKeys: String, CodingKey { case id, status, headers, body, url, error, sqlite }

        func checkedForDelivery() -> Self {
            publication?() == false ? .init(id: id, error: "unavailable") : self
        }
    }

    struct SQLitePayload: Encodable, Sendable {
        let database: Data
        let statement: String
    }

    private let lock = NSLock()
    private var tasks: [Int: Task<Void, Never>] = [:]
    private var streams: [Int: MacOSReviewedHTTPBodyStream] = [:]
    private var completed: [Reply] = []
    private var lastID = 0
    private var sqliteRequests = 0
    private var closed = false
    private let authorized: @Sendable () -> Bool
    private let authenticationAuthorized: @Sendable () -> Bool
    private let writeAuthorized: @Sendable () -> Bool
    private let fileAuthorized: @Sendable () -> Bool
    #if KEYLANE_LOCAL_STORE_TEST
    var trialFetch: TrialFetch?
    #endif
    private let transport: MacOSReviewedHTTP?
    private let unixHTTP: MacOSReviewedUnixHTTP?
    private let localName: MacOSReviewedLocalName?
    private let sockets: MacOSReviewedSockets?
    private let allowVirtualSQLiteNames: Bool

    init(transport: MacOSReviewedHTTP?, allowVirtualSQLiteNames: Bool = false, fileAuthorized: @escaping @Sendable () -> Bool = { false },
         localName: MacOSReviewedLocalName? = nil, unixHTTP: MacOSReviewedUnixHTTP? = nil,
         socketOpen: MacOSReviewedSockets.Open? = nil,
         writeAuthorized: @escaping @Sendable () -> Bool = { false },
         authenticationAuthorized: @escaping @Sendable () -> Bool = { false },
         authorized: @escaping @Sendable () -> Bool) {
        self.unixHTTP = unixHTTP
        self.localName = localName
        if let transport, let socketOpen {
            sockets = MacOSReviewedSockets(transport: transport, allowed: { authorized() && writeAuthorized() }, open: socketOpen)
        } else { sockets = nil }
        self.transport = transport
        self.allowVirtualSQLiteNames = allowVirtualSQLiteNames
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
                if (command.kind != .socket && command.socket != nil) ||
                    (command.kind != .unixHTTP && command.socketPath != nil) ||
                    (command.kind != .fetch && command.kind != .streamOpen &&
                        (command.redirect != nil || (command.kind != .unixHTTP && command.body != nil))) ||
                    (command.kind != .streamRead && command.stream != nil) ||
                    (command.kind != .sqlite && command.statement != nil) ||
                    (command.kind != .aiAsk && (command.prompt != nil || command.modelSelector != nil)) {
                    throw MacOSReviewedViewSession.Failure.invalidReply
                }
                switch command.kind {
                case .localName:
                    guard command.id > issued, occupied.count < 8, command.method == nil, command.headers == nil,
                          let name = command.url, MacOSReviewedLocalName.canonical(name) != nil else {
                        throw MacOSReviewedViewSession.Failure.invalidReply
                    }
                    occupied.insert(command.id)
                    issued = command.id
                case .socket:
                    guard command.id > issued, occupied.count < 8, command.url == nil, command.method == nil,
                          command.headers == nil, command.socket?.valid == true else {
                        throw MacOSReviewedViewSession.Failure.invalidReply
                    }
                    occupied.insert(command.id)
                    issued = command.id
                case .aiAsk:
                    guard command.id > issued, occupied.count < 8, command.url == nil, command.method == nil,
                          command.headers == nil, let prompt = command.prompt,
                          (1...4096).contains(prompt.utf8.count), !prompt.utf8.contains(0),
                          command.modelSelector.map({ (1...128).contains($0.utf8.count) &&
                              $0.utf8.allSatisfy { (33...126).contains($0) } }) ?? true else {
                        throw MacOSReviewedViewSession.Failure.invalidReply
                    }
                    occupied.insert(command.id)
                    issued = command.id
                case .cancel, .streamClose:
                    guard command.id <= issued, command.url == nil, command.method == nil, command.headers == nil else {
                        throw MacOSReviewedViewSession.Failure.invalidReply
                    }
                    occupied.remove(command.id)
                case .sqlite:
                    guard command.id > issued, occupied.count < 8, command.method == nil, command.headers == nil,
                          let token = command.url, (MacOSReviewedFileSelection.isToken(token) ||
                              (allowVirtualSQLiteNames && MacOSReviewedSQLiteReferenceController.validVirtualName(token))),
                          let statement = command.statement, (1...4096).contains(statement.utf8.count), !statement.utf8.contains(0)
                    else { throw MacOSReviewedViewSession.Failure.invalidReply }
                    occupied.insert(command.id)
                    issued = command.id
                case .interaction:
                    guard command.id > issued, occupied.count < 8, command.headers == nil,
                          MacOSReviewedDesktopAction.Interaction(method: command.method, payload: command.url) != nil
                    else { throw MacOSReviewedViewSession.Failure.invalidReply }
                    occupied.insert(command.id)
                    issued = command.id
                case .desktop:
                    guard command.id > issued, occupied.count < 8, command.headers == nil,
                          let query = command.method.flatMap(MacOSReviewedDesktopAction.Query.init(rawValue:)),
                          !query.readsWindows, (!query.requiresFile || command.url != nil), (query.acceptsFile || command.url == nil),
                          command.url.map(MacOSReviewedFileSelection.isToken) ?? true else {
                        throw MacOSReviewedViewSession.Failure.invalidReply
                    }
                    occupied.insert(command.id)
                    issued = command.id
                case .streamRead:
                    guard command.id > issued, let stream = command.stream, (1...issued).contains(stream),
                          command.url == nil, command.method == nil, command.headers == nil, occupied.count < 8
                    else { throw MacOSReviewedViewSession.Failure.invalidReply }
                    occupied.insert(command.id)
                    issued = command.id
                case .fetch, .streamOpen, .unixHTTP:
                    if command.kind == .unixHTTP {
                        guard let path = command.socketPath, path.hasPrefix("/"), path.utf8.count < 104,
                              !path.utf8.contains(0) else { throw MacOSReviewedViewSession.Failure.invalidReply }
                    }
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
                sqlite: (Command) -> (@Sendable () async -> Reply)? = { _ in nil },
                aiAsk: (Command) -> (@Sendable () async -> Reply)? = { _ in nil },
                interaction: (Command) -> (@Sendable () async -> Reply)? = { _ in nil },
                fileRead: (Command) -> (@Sendable () -> Data?)? = { _ in nil }, desktop: (Command) -> Reply = { .init(id: $0.id, error: "denied") }) throws {
        try validate(commands)
        for command in commands {
            switch command.kind {
            case .cancel, .streamClose:
                lock.withLock {
                    tasks.removeValue(forKey: command.id)?.cancel()
                    streams.removeValue(forKey: command.id)?.close()
                    completed.removeAll { $0.id == command.id }
                }
            case .unixHTTP:
                try lock.withLock {
                    guard !closed, command.id > lastID, tasks.count + completed.count < 8,
                          let path = command.socketPath, let url = command.url, let method = command.method,
                          let headers = command.headers else { throw MacOSReviewedViewSession.Failure.invalidReply }
                    lastID = command.id
                    guard let unixHTTP, tasks.count < 4 else {
                        completed.append(.init(id: command.id, error: "denied"))
                        return
                    }
                    tasks[command.id] = Task.detached { [weak self, authorized, writeAuthorized] in
                        do {
                            guard authorized(), writeAuthorized() else { throw CancellationError() }
                            let reply = try await unixHTTP.perform(path: path, url: url, method: method,
                                headers: headers, body: command.body ?? Data())
                            self?.complete(.init(id: command.id, status: reply.status, headers: reply.headers,
                                body: reply.body, url: url, publication: { authorized() && writeAuthorized() && unixHTTP.allowed }))
                        } catch {
                            self?.complete(.init(id: command.id, error: "unavailable"))
                        }
                    }
                }
            case .localName:
                try lock.withLock {
                    guard !closed, command.id > lastID, tasks.count + completed.count < 8, let name = command.url
                    else { throw MacOSReviewedViewSession.Failure.invalidReply }
                    lastID = command.id
                    guard let localName, tasks.count < 4 else {
                        completed.append(.init(id: command.id, error: "denied"))
                        return
                    }
                    tasks[command.id] = Task.detached { [weak self, authorized, writeAuthorized] in
                        do {
                            guard authorized(), writeAuthorized() else { throw CancellationError() }
                            let addresses = try await localName.lookup(name)
                            let body = try JSONEncoder().encode(addresses)
                            self?.complete(.init(id: command.id, status: 200, headers: [:], body: body,
                                url: "localName", publication: { authorized() && writeAuthorized() && localName.allowed }))
                        } catch {
                            self?.complete(.init(id: command.id, error: "unavailable"))
                        }
                    }
                }
            case .socket:
                try lock.withLock {
                    guard !closed, command.id > lastID, tasks.count + completed.count < 8, let packet = command.socket
                    else { throw MacOSReviewedViewSession.Failure.invalidReply }
                    lastID = command.id
                    guard let sockets, tasks.count < 4 else {
                        completed.append(.init(id: command.id, error: "denied"))
                        return
                    }
                    tasks[command.id] = Task.detached { [weak self, authorized, writeAuthorized] in
                        do {
                            let value = try await sockets.perform(packet)
                            let body = try JSONEncoder().encode(value)
                            self?.complete(.init(id: command.id, status: 200, headers: [:], body: body,
                                                 url: "socket", publication: { authorized() && writeAuthorized() }))
                        } catch {
                            self?.complete(.init(id: command.id, error: "unavailable"))
                        }
                    }
                }
            case .interaction, .sqlite, .aiAsk:
                let isSQLite = command.kind == .sqlite
                let perform = command.kind == .aiAsk ? aiAsk(command) : (isSQLite ? sqlite(command) : interaction(command))
                try lock.withLock {
                    guard !closed, command.id > lastID, tasks.count + completed.count < 8
                    else { throw MacOSReviewedViewSession.Failure.invalidReply }
                    lastID = command.id
                    if isSQLite {
                        guard sqliteRequests < 8, tasks.count < 4 else {
                            completed.append(.init(id: command.id, error: "limit"))
                            return
                        }
                        sqliteRequests += 1
                    }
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
            case .streamRead:
                try lock.withLock {
                    guard !closed, command.id > lastID, tasks.count + completed.count < 8, let handle = command.stream
                    else { throw MacOSReviewedViewSession.Failure.invalidReply }
                    lastID = command.id
                    guard tasks.count < 4, let stream = streams[handle] else {
                        completed.append(.init(id: command.id, error: "unavailable"))
                        return
                    }
                    tasks[command.id] = Task { [weak self] in
                        do {
                            let bytes = try await stream.next()
                            if bytes == nil { self?.closeStream(handle) }
                            self?.complete(.init(id: command.id, status: bytes == nil ? 204 : 200,
                                headers: [:], body: bytes ?? Data(), url: "stream",
                                publication: { stream.isAuthorizedForDelivery() }))
                        } catch {
                            self?.closeStream(handle)
                            if !(error is CancellationError) {
                                self?.complete(.init(id: command.id, error: (error as? MacOSReviewedHTTP.Failure)?.rawValue ?? "unavailable"))
                            }
                        }
                    }
                }
            case .fetch, .streamOpen:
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
                    #if KEYLANE_LOCAL_STORE_TEST
                    let trial = command.kind == .fetch ? trialFetch : nil
                    let transport = trial == nil ? self.transport : trial?.transport(for: url)
                    #endif
                    guard tasks.count < 4, let transport else {
                        completed.append(.init(id: command.id, error: transport == nil ? "denied" : "limit"))
                        return
                    }
                    let request = MacOSReviewedHTTP.Request(url: url, method: method, headers: headers, body: command.body, redirect: command.redirect)
                    let methodAuthorized = request.writes ? writeAuthorized : authorized
                    let authenticationAuthorized = self.authenticationAuthorized
                    let permitted: @Sendable () -> Bool = {
                        #if KEYLANE_LOCAL_STORE_TEST
                        if let trial { return trial.allowed() }
                        #endif
                        return methodAuthorized() && (!request.authenticated || authenticationAuthorized())
                    }
                    tasks[command.id] = Task.detached(priority: .utility) { [weak self, permitted] in
                        let result: Reply
                        do {
                            try Task.checkCancellation()
                            guard permitted() else { throw MacOSReviewedHTTP.Failure.denied }
                            if command.kind == .streamOpen {
                                let stream = try await transport.openJSON(request, allowAuthentication: request.authenticated, authorized: permitted)
                                self?.completeStream(command.id, stream)
                                return
                            }
                            #if KEYLANE_LOCAL_STORE_TEST
                            let watcher = trial.map { lease in
                                Task.detached { [weak self] in
                                    while !Task.isCancelled {
                                        guard lease.allowed() else {
                                            self?.revokeFetch(command.id)
                                            return
                                        }
                                        try await Task.sleep(for: .milliseconds(50))
                                    }
                                }
                            }
                            defer { watcher?.cancel() }
                            #endif
                            let value = try await transport.fetch(request, allowAuthentication: request.authenticated, authorized: permitted)
                            try Task.checkCancellation()
                            guard permitted() else { throw MacOSReviewedHTTP.Failure.denied }
                            // A reply can wait in the mailbox after I/O has completed.
                            // Recheck the same method/auth grant just before serialization.
                            result = .init(id: command.id, status: value.status, headers: value.headers,
                                           body: value.body, url: value.url, publication: permitted)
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

    #if KEYLANE_LOCAL_STORE_TEST
    private func revokeFetch(_ id: Int) {
        lock.withLock {
            if let task = tasks.removeValue(forKey: id) {
                task.cancel()
                completed.append(.init(id: id, error: "denied"))
            }
        }
    }
    #endif

    private func completeStream(_ id: Int, _ stream: MacOSReviewedHTTPBodyStream) {
        lock.withLock {
            guard !closed, tasks.removeValue(forKey: id) != nil else {
                stream.close()
                return
            }
            guard streams.count < 2 else {
                stream.close()
                completed.append(.init(id: id, error: "limit"))
                return
            }
            streams[id] = stream
            completed.append(.init(id: id, status: 200, headers: [:], body: Data(), url: "stream:\(id)",
                                   publication: { stream.isAuthorizedForDelivery() }))
        }
    }

    private func closeStream(_ id: Int) {
        lock.withLock { streams.removeValue(forKey: id)?.close() }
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
        if let sockets { Task { await sockets.stop() } }
        lock.withLock {
            closed = true
            for task in tasks.values { task.cancel() }
            tasks.removeAll()
            streams.values.forEach { $0.close() }
            streams.removeAll()
            completed.removeAll()
        }
    }
}

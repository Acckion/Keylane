import Darwin
import Foundation
import ImageIO
import KeylaneCore
import Vision

/// A private, byte-only transport. The child never receives a file path, a
/// bookmark, a database handle or access to the pasteboard.
enum ImageRecognitionWorkerEntry {
    static let argument = "--image-recognition-worker"
    static let maximumImageBytes = 64 * 1024 * 1024
    fileprivate static let maximumReplyBytes = 2 * 1024 * 1024

    fileprivate enum Operation: UInt8 {
        case fastOCR, accurateOCR, qr, fastThumbnailOCR, accurateThumbnailOCR

        init(mode: ImageTextRecognition, accurate: Bool, thumbnail: Bool) {
            switch (mode, thumbnail, accurate) {
            case (.qr, _, _): self = .qr
            case (.ocr, true, true): self = .accurateThumbnailOCR
            case (.ocr, true, false): self = .fastThumbnailOCR
            case (.ocr, false, true): self = .accurateOCR
            case (.ocr, false, false): self = .fastOCR
            }
        }

        func recognize(_ data: Data, work: ImageTextRecognitionWork = .init()) throws -> String {
            let handler: VNImageRequestHandler
            if self == .fastThumbnailOCR || self == .accurateThumbnailOCR {
                guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
                    throw OCRWorkerError.invalidImage
                }
                handler = try Self.thumbnailHandler(source)
            } else {
                handler = VNImageRequestHandler(data: data)
            }
            return try (self == .qr ? ImageTextRecognition.qr : .ocr).recognize(
                in: handler, accurate: self == .accurateOCR || self == .accurateThumbnailOCR, work: work)
        }

        static func thumbnailHandler(_ source: CGImageSource) throws -> VNImageRequestHandler {
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2560
            ] as CFDictionary) else { throw OCRWorkerError.invalidImage }
            return VNImageRequestHandler(cgImage: image)
        }
    }

    static func run() -> Never {
        let input = FileHandle.standardInput
        let output = FileHandle.standardOutput
        do {
            while let header = try OCRFrame.read(input, count: 1, allowingEOF: true) {
                guard let code = header.first, let operation = Operation(rawValue: code) else { exit(2) }
                try autoreleasepool {
                    let image = try OCRFrame.readPayload(input, limit: maximumImageBytes)
                    let reply: Data
                    do {
                        let text = try operation.recognize(image)
                        let encoded = Data(text.utf8)
                        guard encoded.count < maximumReplyBytes else { throw OCRWorkerError.invalidFrame }
                        reply = Data([0]) + encoded
                    } catch {
                        reply = Data([1])
                    }
                    try OCRFrame.writePayload(output, data: reply)
                }
            }
            exit(0)
        } catch { exit(2) }
    }
}

private enum OCRWorkerError: Error {
    case invalidFrame, invalidImage, disconnected, unavailable, recognitionFailed
}

private enum OCRFrame {
    static func read(_ handle: FileHandle, count: Int, allowingEOF: Bool = false) throws -> Data? {
        var bytes = Data()
        while bytes.count < count {
            guard let next = try handle.read(upToCount: count - bytes.count), !next.isEmpty else {
                if allowingEOF && bytes.isEmpty { return nil }
                throw OCRWorkerError.disconnected
            }
            if bytes.isEmpty && next.count == count { return next }
            bytes.append(next)
        }
        return bytes
    }

    static func readPayload(_ handle: FileHandle, limit: Int) throws -> Data {
        guard let header = try read(handle, count: 4) else { throw OCRWorkerError.disconnected }
        let length = header.reduce(0) { ($0 << 8) | Int($1) }
        guard length > 0, length <= limit else { throw OCRWorkerError.invalidFrame }
        guard let bytes = try read(handle, count: length) else { throw OCRWorkerError.disconnected }
        return bytes
    }

    static func writePayload(_ handle: FileHandle, data: Data) throws {
        let n = UInt32(data.count)
        try handle.write(contentsOf: Data([UInt8(n >> 24), UInt8(truncatingIfNeeded: n >> 16),
                                            UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n)]))
        try handle.write(contentsOf: data)
    }
}

/// Serializes OCR calls and owns one lazily launched child. An interrupted
/// request retires the channel before another request is allowed to start.
final class ImageRecognitionWorker: @unchecked Sendable {
    static let shared = ImageRecognitionWorker()
    private typealias Operation = ImageRecognitionWorkerEntry.Operation
    private let queue = DispatchQueue(label: "org.keylane.image-recognition-process", qos: .utility)
    private let executable: URL?
    private let arguments: [String]
    private let idleDelay: TimeInterval
    private let timeout: TimeInterval
    private var session: Session?
    private var idle: DispatchWorkItem?

    init(executable: URL? = Bundle.main.executableURL,
         arguments: [String] = [ImageRecognitionWorkerEntry.argument],
         idleDelay: TimeInterval = 20, timeout: TimeInterval = 30) {
        self.executable = executable
        self.arguments = arguments
        self.idleDelay = idleDelay
        self.timeout = timeout
    }

    func recognize(_ image: Data, mode: ImageTextRecognition = .ocr, accurate: Bool,
                   work: ImageTextRecognitionWork) throws -> String {
        guard !work.cancelled else { throw CancellationError() }
        let operation = Operation(mode: mode, accurate: accurate, thumbnail: false)
        if image.count > ImageRecognitionWorkerEntry.maximumImageBytes {
            return try operation.recognize(image, work: work)
        }
        return try send(image, operation: operation, work: work)
    }

    /// Authorization, cloud policy and identity checks stay at the call site.
    /// Pass only image bytes to the worker, not the URL or its access grant.
    func recognize(file: URL, mode: ImageTextRecognition = .ocr, accurate: Bool, thumbnail: Bool = false,
                   work: ImageTextRecognitionWork) throws -> String {
        guard !work.cancelled else { throw CancellationError() }
        let limit = ImageRecognitionWorkerEntry.maximumImageBytes
        let operation = Operation(mode: mode, accurate: accurate, thumbnail: thumbnail)
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        if try handle.seekToEnd() <= UInt64(limit) {
            try handle.seek(toOffset: 0)
            if let data = try handle.read(upToCount: limit + 1), data.count <= limit {
                return try send(data, operation: operation, work: work)
            }
        }
        // Keep the existing behavior for files too large for the local IPC budget.
        guard !work.cancelled else { throw CancellationError() }
        let handler: VNImageRequestHandler
        if thumbnail && mode == .ocr {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { throw OCRWorkerError.invalidImage }
            handler = try Operation.thumbnailHandler(source)
        } else {
            handler = VNImageRequestHandler(url: file)
        }
        return try mode.recognize(in: handler, accurate: accurate, work: work)
    }

    private func send(_ image: Data, operation: Operation, work: ImageTextRecognitionWork) throws -> String {
        guard !image.isEmpty, image.count <= ImageRecognitionWorkerEntry.maximumImageBytes else {
            throw OCRWorkerError.invalidFrame
        }
        return try queue.sync {
            guard !work.cancelled else { throw CancellationError() }
            idle?.cancel()
            idle = nil
            for attempt in 0...1 {
                do {
                    let active: Session
                    if let session { active = session }
                    else {
                        guard let executable else { throw OCRWorkerError.unavailable }
                        active = try Session(executable: executable, arguments: arguments)
                        session = active
                    }
                    let request = Request(session: active)
                    let timer = DispatchWorkItem { request.interrupt(.timeout) }
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: timer)
                    let result = Result {
                        try work.withCancellationHandler({ request.interrupt(.cancelled) }) {
                            try active.channel.write(contentsOf: Data([operation.rawValue]))
                            try OCRFrame.writePayload(active.channel, data: image)
                            return try OCRFrame.readPayload(active.channel, limit: ImageRecognitionWorkerEntry.maximumReplyBytes)
                        }
                    }
                    let interruption = request.finish()
                    timer.cancel()
                    if work.cancelled || interruption == .cancelled { throw CancellationError() }
                    if interruption == .timeout { throw LocalImageTextRecognition.Failure.timeLimit }
                    let reply = try result.get()
                    switch reply.first {
                    case 0:
                        guard let text = String(data: reply.dropFirst(), encoding: .utf8) else {
                            throw OCRWorkerError.invalidFrame
                        }
                        scheduleIdleExit()
                        return text
                    case 1 where reply.count == 1:
                        scheduleIdleExit()
                        throw OCRWorkerError.recognitionFailed
                    default:
                        throw OCRWorkerError.invalidFrame
                    }
                } catch OCRWorkerError.recognitionFailed {
                    throw OCRWorkerError.recognitionFailed
                } catch {
                    retire()
                    if work.cancelled { throw CancellationError() }
                    if error is CancellationError || error is LocalImageTextRecognition.Failure || attempt == 1 { throw error }
                }
            }
            throw OCRWorkerError.unavailable
        }
    }

    func stop() { queue.async { self.retire() } }

    private func scheduleIdleExit() {
        let task = DispatchWorkItem { [weak self] in self?.retire() }
        idle = task
        queue.asyncAfter(deadline: .now() + idleDelay, execute: task)
    }

    private func retire() {
        idle?.cancel()
        idle = nil
        session?.close()
        session = nil
    }

    private final class Request: @unchecked Sendable {
        enum Reason { case timeout, cancelled }
        private let lock = NSLock()
        private var finished = false
        private var reason: Reason?
        private let session: Session
        init(session: Session) { self.session = session }
        func interrupt(_ reason: Reason) {
            lock.withLock {
                guard !finished, self.reason == nil else { return }
                self.reason = reason
                session.interrupt()
            }
        }
        func finish() -> Reason? {
            lock.withLock { finished = true; return reason }
        }
    }

    private final class Session: @unchecked Sendable {
        let channel: FileHandle
        private let process = Process()
        private let lock = NSLock()
        private var interrupted = false

        init(executable: URL, arguments: [String]) throws {
            var pair: [Int32] = [-1, -1]
            guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw OCRWorkerError.unavailable }
            let parent = FileHandle(fileDescriptor: pair[0], closeOnDealloc: true)
            let child = FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)
            channel = parent
            // The worker must not inherit a reference to its own peer. It exits
            // on EOF if the host goes away, even without a shutdown message.
            guard fcntl(pair[0], F_SETFD, FD_CLOEXEC) == 0,
                  fcntl(pair[1], F_SETFD, FD_CLOEXEC) == 0 else { throw OCRWorkerError.unavailable }
            var noSignal: Int32 = 1
            for fd in pair {
                guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal,
                                 socklen_t(MemoryLayout<Int32>.size)) == 0 else { throw OCRWorkerError.unavailable }
            }
            process.executableURL = executable
            process.arguments = arguments
            process.standardInput = child
            process.standardOutput = child
            // No recognition data or filesystem paths in diagnostic output.
            process.standardError = FileHandle.nullDevice
            try process.run()
            try? child.close()
        }

        func interrupt() {
            lock.withLock {
                guard !interrupted else { return }
                interrupted = true
                _ = shutdown(channel.fileDescriptor, SHUT_RDWR)
                if process.isRunning { process.terminate() }
            }
        }

        func close() {
            interrupt()
            process.waitUntilExit()
            try? channel.close()
        }
    }
}

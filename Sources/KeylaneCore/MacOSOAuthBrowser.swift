import AppKit
import AuthenticationServices

@MainActor
package enum MacOSOAuthBrowser {
    enum Failure: Error { case unavailableWindow, startFailed, invalidResponse }

    // The caller owns request validation and must verify redirect identity and state.
    package static func authorize(url: URL, callbackScheme: String, anchor: NSWindow) async throws -> URL {
        let presenter = Presenter(anchor)
        let attempt = Attempt()
        let browser = ASWebAuthenticationSession(url: url, callback: .customScheme(callbackScheme)) {
            redirect, error in
            attempt.receive(redirect, error)
        }
        browser.presentationContextProvider = presenter
        defer { withExtendedLifetime(presenter) {} }
        let center = NotificationCenter.default
        let observer = center.addObserver(forName: NSWindow.willCloseNotification, object: anchor, queue: nil) {
            _ in attempt.invalidate()
        }
        defer { center.removeObserver(observer) }
        return try await attempt.wait(isValid: { anchor.isVisible }, start: { browser.start() }, cancel: { browser.cancel() })
    }

    private final class Presenter: NSObject, ASWebAuthenticationPresentationContextProviding {
        let window: NSWindow
        init(_ window: NSWindow) { self.window = window }
        nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
            window
        }
    }

    final class Attempt: Sendable {
        private enum Event: Sendable { case closed, response(Result<URL, Error>) }
        private let channel = AsyncStream<Event>.makeStream(bufferingPolicy: .bufferingOldest(1))

        func invalidate() { channel.continuation.yield(.closed) }

        func receive(_ url: URL?, _ error: Error?) {
            let result: Result<URL, Error>
            if let error {
                result = .failure((error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                    ? CancellationError() : error)
            } else if let url {
                result = .success(url)
            } else {
                result = .failure(Failure.invalidResponse)
            }
            channel.continuation.yield(.response(result))
        }

        @MainActor
        func wait(isValid: () -> Bool, start: () -> Bool, cancel: () -> Void) async throws -> URL {
            defer { channel.continuation.finish() }
            try Task.checkCancellation()
            guard isValid() else { throw Failure.unavailableWindow }
            guard start() else { throw Failure.startFailed }
            var iterator = channel.stream.makeAsyncIterator()
            let event = await iterator.next()
            if Task.isCancelled || event == nil {
                cancel()
                throw CancellationError()
            }
            guard case .response(let result) = event, isValid() else {
                cancel()
                throw Failure.unavailableWindow
            }
            return try result.get()
        }
    }
}

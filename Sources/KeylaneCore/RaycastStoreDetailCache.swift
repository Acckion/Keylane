import Foundation

extension RaycastPublicCatalog {
    /// A failed manifest must not start a new request every time its row scrolls into view.
    /// The product page can retry that source without refreshing the directory.
    package final class DetailCache {
        package private(set) var metadata: [String: Details] = [:]
        private var failures: [String: String] = [:]
        private var attempts: [String: UUID] = [:]

        package init() {}

        package func failed(_ source: RaycastStoreSource) -> Bool {
            failures[source.slug] == source.revision
        }

        package func invalidate(_ slug: String) {
            attempts[slug] = nil
            failures[slug] = nil
            metadata[slug] = nil
        }

        package func reset(keeping slug: String?) {
            metadata = metadata.filter { $0.key == slug }
            clearFailures()
        }

        package func clearFailures() {
            attempts.removeAll()
            failures.removeAll()
        }

        /// Returns true only when the caller should redraw the current page.
        @MainActor package func load(_ source: RaycastStoreSource, retry: Bool = false,
                                     isCurrent: () -> Bool, fetch: () async throws -> Details) async -> Bool {
            let slug = source.slug
            guard !Task.isCancelled, isCurrent(), metadata[slug] == nil,
                  retry || !failed(source) else { return false }
            let attempt = UUID()
            attempts[slug] = attempt
            defer { if attempts[slug] == attempt { attempts[slug] = nil } }
            let info: Details?
            do { info = try await fetch() }
            catch is CancellationError { return false }
            catch let error as URLError where error.code == .cancelled { return false }
            catch { info = nil }
            guard !Task.isCancelled, attempts[slug] == attempt, isCurrent() else { return false }
            failures[slug] = info == nil ? source.revision : nil
            metadata[slug] = info
            return true
        }
    }
}

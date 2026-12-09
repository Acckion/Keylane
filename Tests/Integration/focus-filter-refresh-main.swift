import AppKit
import Foundation

struct FocusSystemFilter: Equatable { var active = false }
enum FocusSystemFilterError: Error { case unavailable }
enum SetFocusFilterIntentError: Error { case notFound }
final class FocusController {
    struct Permission { var available = true }
    var permission = Permission()
    var message = ""
    var results: [(Bool, Bool)] = []
    func applySystemFilter(_ request: FocusSystemFilter, recovering: Bool) throws { results.append((request.active, recovering)) }
}
struct KeylaneFocusFilter {
    static var requests = 0
    static var active = 0
    static var maxActive = 0
    static var current: Self {
        get async throws {
            await MainActor.run {
                requests += 1
                active += 1
                maxActive = max(maxActive, active)
            }
            // OS work can already have started before Swift cancels the task.
            await withCheckedContinuation { continuation in
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.08) { continuation.resume() }
            }
            await MainActor.run { active -= 1 }
            return .init()
        }
    }
    func request() throws -> FocusSystemFilter { .init() }
}
@main struct Replay {
    @MainActor static func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        preconditionFailure("Focus fixture timed out")
    }

    @MainActor static func main() async throws {
        _ = NSApplication.shared
        var gate = FocusFilterLookupGate()
        precondition(gate.request(.activation, at: 1) == .start)
        precondition(gate.finish() == nil)
        precondition(gate.request(.activation, at: 30) == .ignored)
        precondition(gate.request(.activation, at: 31) == .start)
        precondition(gate.request(.recovery, at: 32) == .queued)
        precondition(gate.request(.permissionRestored, at: 32) == .queued)
        precondition(gate.finish() == .recovery)
        print("PASS 30-second activation cooldown and priority recovery")

        let controller = FocusController()
        controller.permission.available = false
        FocusFilterRuntime.attach(controller)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        await Task.yield()
        precondition(KeylaneFocusFilter.requests == 0)

        controller.permission.available = true
        FocusFilterRuntime.refresh(.recovery)
        for _ in 0..<40 {
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try await wait { controller.results.count == 1 }
        precondition(KeylaneFocusFilter.requests == 1 && KeylaneFocusFilter.maxActive == 1)
        precondition(controller.results[0].1, "Activation must not discard startup recovery")
        print("PASS startup and 40 activations use one lookup; disabled Focus uses zero")

        FocusFilterRuntime.refresh(.permissionRestored)
        try await wait { KeylaneFocusFilter.active == 1 }
        FocusFilterRuntime.refresh(.recovery)
        try FocusFilterRuntime.deliver(.init(active: true))
        precondition(controller.results.count == 2 && controller.results.last?.0 == true && controller.results.last?.1 == true)
        try await wait { KeylaneFocusFilter.active == 0 }
        try await Task.sleep(nanoseconds: 10_000_000)
        precondition(KeylaneFocusFilter.requests == 2 && controller.results.count == 2)
        print("PASS direct system delivery bypasses throttling and supersedes queued/current reads")

        FocusFilterRuntime.refresh(.permissionRestored)
        try await wait { KeylaneFocusFilter.active == 1 }
        FocusFilterRuntime.detach()
        let next = FocusController()
        FocusFilterRuntime.attach(next)
        try await wait { next.results.count == 1 }
        precondition(KeylaneFocusFilter.requests == 4 && KeylaneFocusFilter.maxActive == 1)
        precondition(controller.results.count == 2 && next.results.last?.1 == true)
        print("PASS retirement and reattach preserve single flight and drop stale results")

        FocusFilterRuntime.refresh(.recovery)
        try await wait { KeylaneFocusFilter.active == 1 }
        next.permission.available = false
        FocusFilterRuntime.permissionUnavailable()
        next.permission.available = true
        FocusFilterRuntime.refresh(.permissionRestored)
        try await wait { next.results.count == 2 }
        precondition(KeylaneFocusFilter.requests == 6 && KeylaneFocusFilter.maxActive == 1)
        precondition(next.results.last?.1 == false, "Retired recovery must not leak at permission restoration")
        FocusFilterRuntime.detach()
        print("PASS permission loss cancels stale work and restoration reads once")
    }
}

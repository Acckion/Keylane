import Dispatch
import Foundation
import JavaScriptCore

/// Owned by one synchronous JSC helper invocation. No callbacks outlive it,
/// including when the supervising host terminates the helper on revocation.
final class ShortCommandTimers {
    private struct Pending {
        let deadline: UInt64
        let callback: JSValue
    }

    private let budget: UInt64 = 2_500_000_000
    private var end: UInt64?
    private var pending: [Int: Pending] = [:]
    private var sequence = 0

    func install(in context: JSContext) {
        let enqueue: @convention(block) (JSValue, JSValue) -> Int = { [weak self] callback, delay in
            guard let self, delay.isNumber, sequence < 32 else { return 0 }
            let ms = delay.toDouble()
            guard ms.isFinite, (0...2_000).contains(ms) else { return 0 }
            let now = DispatchTime.now().uptimeNanoseconds
            let limit = end ?? now + budget
            let deadline = now + UInt64((ms * 1_000_000).rounded(.up))
            guard deadline <= limit else { return 0 }
            end = limit
            sequence += 1
            pending[sequence] = .init(deadline: deadline, callback: callback)
            return sequence
        }
        let remove: @convention(block) (JSValue) -> Void = { [weak self] id in
            guard id.isNumber, let number = Int(exactly: id.toDouble()) else { return }
            self?.pending.removeValue(forKey: number)
        }
        let bind = context.evaluateScript("""
            ((enqueue, remove) => {
              const apply = Reflect.apply;
              const { defineProperties } = Object;
              defineProperties(globalThis, {
                setTimeout: { value(callback, delay = 0, ...args) {
                  if (typeof callback !== "function") throw new TypeError("Expected timer callback");
                  const id = enqueue(() => apply(callback, undefined, args), delay);
                  if (!id) throw new RangeError("Timer budget exceeded");
                  return id;
                }},
                clearTimeout: { value(id) { remove(id); }}
              });
            })
            """)
        bind?.call(withArguments: [enqueue, remove])
    }

    func fireNext() -> Bool {
        guard let end, let next = pending.min(by: {
            $0.value.deadline == $1.value.deadline ? $0.key < $1.key : $0.value.deadline < $1.value.deadline
        }) else { return false }
        let now = DispatchTime.now().uptimeNanoseconds
        guard now <= end else { return false }
        if next.value.deadline > now {
            Thread.sleep(forTimeInterval: Double(next.value.deadline - now) / 1_000_000_000)
        }
        guard DispatchTime.now().uptimeNanoseconds <= end else { return false }
        pending.removeValue(forKey: next.key)
        next.value.callback.call(withArguments: [])
        return true
    }
}

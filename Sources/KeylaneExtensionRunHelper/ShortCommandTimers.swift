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
              // Stable public handles span all globals and imports. Each repeat
              // still consumes a new slot in the native invocation budget.
              const active = Object.create(null);
              const numeric = Number;
              const schedule = (callback, delay, args, repeating) => {
                if (typeof callback !== "function") return 0;
                const ms = Math.max(0, numeric(delay) || 0);
                const queue = milliseconds => {
                  const token = enqueue(deliver, milliseconds);
                  if (!token) throw new RangeError("Timer budget exceeded");
                  return token;
                };
                const receiver = { callback, args, repeats: repeating };
                const deliver = () => {
                  if (!active[handle]) return;
                  if (!repeating) delete active[handle];
                  try { apply(receiver.callback, receiver, receiver.args); }
                  finally {
                    if (repeating && active[handle]) active[handle] = queue(ms < 1 ? 1 : ms);
                  }
                };
                const handle = queue(ms);
                active[handle] = handle;
                return handle;
              };
              const cancel = value => {
                const handle = numeric(value);
                const token = active[handle];
                if (!token) return;
                delete active[handle];
                remove(token);
              };
              defineProperties(globalThis, {
                setTimeout: { value: (fn, ms, ...args) => schedule(fn, ms, args, false) },
                setInterval: { value: (fn, ms, ...args) => schedule(fn, ms, args, true) },
                setImmediate: { value: (fn, ...args) => schedule(fn, 0, args, false) },
                clearTimeout: { value: cancel },
                clearInterval: { value: cancel },
                clearImmediate: { value: cancel }
              });
            })
            """)
        bind?.call(withArguments: [enqueue, remove])
    }

    /// Nonblocking check for the synthetic duplex loop; existing fireNext is unchanged.
    func fireReady() -> Bool {
        guard let end, let next = pending.min(by: {
            $0.value.deadline == $1.value.deadline ? $0.key < $1.key : $0.value.deadline < $1.value.deadline
        }) else { return false }
        let now = DispatchTime.now().uptimeNanoseconds
        guard now <= end, next.value.deadline <= now else { return false }
        pending.removeValue(forKey: next.key)
        next.value.callback.call(withArguments: [])
        return true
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

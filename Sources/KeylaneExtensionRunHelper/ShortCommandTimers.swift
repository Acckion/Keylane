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

    private let budget: UInt64
    private let maximumDelay: Double
    private let deliveryLimit: Int

    init(windowSeconds: Int? = nil) {
        if let seconds = windowSeconds {
            budget = UInt64(seconds) * 1_000_000_000
            maximumDelay = Double(seconds) * 1_000
            deliveryLimit = 4096
        } else {
            budget = 2_500_000_000
            maximumDelay = 2_000
            deliveryLimit = 32
        }
    }
    private var end: UInt64?
    private var pending: [Int: Pending] = [:]
    private var firing: (token: Int, deadline: UInt64, started: UInt64)?
    private var sequence = 0

    func install(in context: JSContext) {
        let enqueue: @convention(block) (JSValue, JSValue, Int) -> Int = { [weak self] callback, delay, previous in
            guard let self, delay.isNumber, sequence < deliveryLimit, pending.count < 32 else { return 0 }
            let ms = delay.toDouble()
            guard ms.isFinite, (0...maximumDelay).contains(ms) else { return 0 }
            let now = DispatchTime.now().uptimeNanoseconds
            let limit = end ?? now + budget
            let deadline: UInt64
            if previous == 0 {
                deadline = (DispatchTime(uptimeNanoseconds: now) + (ms / 1_000)).uptimeNanoseconds
            } else {
                // Keep the original phase. Coalesce ticks already due when this
                // delivery began, including when the preceding callback ran long.
                guard let firing, previous == firing.token else { return 0 }
                let period = max(UInt64(ms * 1_000_000), 1_000_000)
                let elapsed = max(firing.started, firing.deadline) - firing.deadline
                deadline = firing.deadline + (elapsed / period + 1) * period
            }
            guard now <= limit, deadline <= limit else { return 0 }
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
              let nextHandle = 1;
              const { defineProperties } = Object;
              // Stable public handles span all globals and imports. Each repeat
              // still consumes a new slot in the native invocation budget.
              const active = Object.create(null);
              const numeric = Number;
              const schedule = (callback, delay, args, repeating) => {
                if (typeof callback !== "function") return 0;
                // Delay conversion can itself register or cancel a timer.
                const handle = nextHandle++;
                active[handle] = 0;
                let ms;
                const queue = previous => {
                  const token = enqueue(deliver, ms, previous);
                  if (!token) throw new RangeError("Timer budget exceeded");
                  return token;
                };
                const receiver = { callback, args, repeats: repeating };
                const deliver = () => {
                  if (!active[handle]) return;
                  if (!repeating) delete active[handle];
                  try { receiver.callback(...receiver.args); }
                  finally {
                    if (repeating && active[handle]) active[handle] = queue(active[handle]);
                  }
                };
                try {
                  ms = Math.max(0, numeric(delay) || 0);
                  if (handle in active) active[handle] = queue(0);
                } catch (error) {
                  delete active[handle];
                  throw error;
                }
                return handle;
              };
              const cancel = value => {
                const handle = numeric(value);
                const token = active[handle];
                delete active[handle];
                if (token) remove(token);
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

    private func deliver(_ token: Int, _ timer: Pending) {
        pending.removeValue(forKey: token)
        firing = (token, timer.deadline, DispatchTime.now().uptimeNanoseconds)
        defer { firing = nil }
        timer.callback.call(withArguments: [])
    }

    /// Nonblocking check for the synthetic duplex loop.
    func fireReady() -> Bool {
        guard let end, let next = pending.min(by: {
            $0.value.deadline == $1.value.deadline ? $0.key < $1.key : $0.value.deadline < $1.value.deadline
        }) else { return false }
        let now = DispatchTime.now().uptimeNanoseconds
        guard now <= end, next.value.deadline <= now else { return false }
        deliver(next.key, next.value)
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
        deliver(next.key, next.value)
        return true
    }
}

import JavaScriptCore

/// Cancellation signals in the isolated extension context; timers remain host-authorized.
func installRuntimeWebAbort(in context: JSContext) {
    context.evaluateScript(#"""
    (() => {
      if (typeof globalThis.AbortController !== 'undefined' || typeof globalThis.AbortSignal !== 'undefined') return;
      const token = {}, states = new WeakMap();
      const state = signal => { const s = states.get(signal); if (!s) throw new TypeError('Invalid AbortSignal'); return s; };
      function fire(signal, reason) {
        const s = state(signal); if (s.aborted) return;
        s.aborted = true;
        s.reason = reason === undefined ? new DOMException('The operation was aborted', 'AbortError') : reason;
        for (const detach of s.cleanup.splice(0)) detach();
        for (const follow of [...s.followers]) follow();
        s.followers.clear();
        signal.dispatchEvent(new Event('abort'));
      }
      class AbortSignal extends EventTarget {
        constructor(key) { super(); if (key !== token) throw new TypeError('Illegal constructor'); states.set(this, {aborted:false, reason:undefined, handler:null, wrapper:null, cleanup:[], followers:new Set()}); }
        get aborted() { return state(this).aborted; }
        get reason() { return state(this).reason; }
        get onabort() { return state(this).handler; }
        set onabort(value) {
          const s = state(this);
          if (typeof value !== 'function') { if (s.wrapper) this.removeEventListener('abort', s.wrapper); s.handler = null; s.wrapper = null; return; }
          s.handler = value;
          if (!s.wrapper) { s.wrapper = event => { const fn = state(this).handler; if (fn) fn.call(this, event); }; this.addEventListener('abort', s.wrapper); }
        }
        throwIfAborted() { const s = state(this); if (s.aborted) throw s.reason; }
        static abort(reason) { const signal = new AbortSignal(token); fire(signal, reason); return signal; }
        static any(signals) {
          if (signals == null || typeof signals[Symbol.iterator] !== 'function') throw new TypeError('Expected iterable signals');
          const list = [];
          for (const signal of signals) { state(signal); if (list.length >= 1024) throw new RangeError('Too many signals'); list.push(signal); }
          const result = new AbortSignal(token);
          for (const source of list) if (source.aborted) { fire(result, source.reason); return result; }
          const unique = [...new Set(list)];
          for (const source of unique) if (state(source).followers.size >= 1024) throw new RangeError('Too many dependent signals');
          try {
            for (const source of unique) {
              const followers = state(source).followers;
              const follow = () => fire(result, source.reason);
              followers.add(follow);
              state(result).cleanup.push(() => followers.delete(follow));
            }
          } catch (error) {
            for (const detach of state(result).cleanup.splice(0)) detach();
            throw error;
          }
          return result;
        }
        static timeout(delay) {
          if (typeof delay !== 'number' || !Number.isInteger(delay) || delay < 0 || delay > 0xffffffff) throw new RangeError('Invalid timeout');
          if (typeof globalThis.setTimeout !== 'function') throw new Error('Timer capability unavailable');
          const result = new AbortSignal(token);
          globalThis.setTimeout(() => fire(result, new DOMException('The operation timed out', 'TimeoutError')), delay);
          return result;
        }
        get [Symbol.toStringTag]() { return 'AbortSignal'; }
      }
      class AbortController {
        #signal = new AbortSignal(token);
        get signal() { return this.#signal; }
        abort(reason) { fire(this.#signal, reason); }
      }
      globalThis.AbortSignal = AbortSignal; globalThis.AbortController = AbortController;
    })();
    """#)
}

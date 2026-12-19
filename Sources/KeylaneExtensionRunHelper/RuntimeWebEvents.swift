import Foundation
import JavaScriptCore

/// Small, non-DOM event primitives for the isolated runtime.
func installRuntimeWebEvents(in context: JSContext, onUncaught: @escaping () -> Void) {
    let report: @convention(block) () -> Void = { onUncaught() }
    let install = context.evaluateScript(#"""
    (report => {
      const asString = value => { if (typeof value === 'symbol') throw new TypeError('Cannot convert a Symbol'); return String(value); };
      if (typeof globalThis.DOMException === 'undefined') {
        const codes = { IndexSizeError: 1, HierarchyRequestError: 3, WrongDocumentError: 4, InvalidCharacterError: 5, NoModificationAllowedError: 7, NotFoundError: 8, NotSupportedError: 9, InUseAttributeError: 10, InvalidStateError: 11, SyntaxError: 12, InvalidModificationError: 13, NamespaceError: 14, InvalidAccessError: 15, SecurityError: 18, NetworkError: 19, AbortError: 20, URLMismatchError: 21, QuotaExceededError: 22, TimeoutError: 23, InvalidNodeTypeError: 24, DataCloneError: 25 };
        globalThis.DOMException = class DOMException extends Error {
          constructor(message = '', name = 'Error') { super(asString(message)); this.name = asString(name); }
          get code() { return Object.hasOwn(codes, this.name) ? codes[this.name] : 0; }
        };
      }
      const states = new WeakMap();
      const state = event => { const s = states.get(event); if (!s) throw new TypeError('Expected an Event'); return s; };
      if (typeof globalThis.Event === 'undefined') globalThis.Event = class Event {
        constructor(type, options = {}) {
          if (!arguments.length) throw new TypeError('Event type is required');
          options = options ?? {};
          states.set(this, { type: asString(type), bubbles: !!options.bubbles, cancelable: !!options.cancelable, composed: !!options.composed, prevented: false, immediate: false, dispatching: false, passive: false, target: null, current: null, time: Date.now() });
        }
        get type() { return state(this).type; } get bubbles() { return state(this).bubbles; } get cancelable() { return state(this).cancelable; } get composed() { return state(this).composed; }
        get defaultPrevented() { return state(this).prevented; } get target() { return state(this).target; } get currentTarget() { return state(this).current; }
        get eventPhase() { return state(this).current ? 2 : 0; } get isTrusted() { return false; } get timeStamp() { return state(this).time; }
        preventDefault() { const s = state(this); if (s.cancelable && !s.passive) s.prevented = true; }
        stopPropagation() { state(this); }
        stopImmediatePropagation() { state(this).immediate = true; }
        composedPath() { const s = state(this); return s.current ? [s.current] : []; }
      };
      const targets = new WeakMap();
      function entries(target) { let list = targets.get(target); if (!list) { list = []; targets.set(target, list); } return list; }
      function remove(target, item) { if (item.removed) return; item.removed = true; const list = entries(target), at = list.indexOf(item); if (at >= 0) list.splice(at, 1); if (item.signal && item.abort) item.signal.removeEventListener('abort', item.abort); }
      if (typeof globalThis.EventTarget === 'undefined') globalThis.EventTarget = class EventTarget {
        addEventListener(type, callback, options = {}) {
          if (arguments.length < 2) throw new TypeError('Two arguments required');
          type = asString(type); if (callback == null) return;
          if (typeof callback !== 'function' && typeof callback !== 'object') return;
          options = typeof options === 'boolean' ? {capture: options} : options ?? {};
          const capture = !!options.capture, signal = options.signal;
          if (signal && signal.aborted) return;
          const list = entries(this); if (list.some(item => item.type === type && item.callback === callback && item.capture === capture)) return;
          if (list.length >= 1024) throw new RangeError('Event listener limit exceeded');
          const item = { type, callback, capture, once: !!options.once, passive: !!options.passive, signal, removed: false };
          if (signal == null) { list.push(item); return; }
          if (typeof signal.addEventListener !== 'function' || typeof signal.removeEventListener !== 'function') throw new TypeError('Invalid signal');
          item.abort = () => remove(this, item);
          // Reserve the slot before calling into the signal. Removal and duplicate checks
          // must see it even if a signal calls back into this target during registration.
          list.push(item);
          try { signal.addEventListener('abort', item.abort, { once: true }); }
          catch (error) {
            try { remove(this, item); } catch (_) { /* Preserve the registration error. */ }
            throw error;
          }
        }
        removeEventListener(type, callback, options = {}) {
          if (arguments.length < 2) throw new TypeError('Two arguments required');
          type = asString(type); const capture = typeof options === 'boolean' ? options : !!options?.capture;
          const item = entries(this).find(item => item.type === type && item.callback === callback && item.capture === capture);
          if (item) remove(this, item);
        }
        dispatchEvent(event) {
          const s = state(event); if (s.dispatching) throw new DOMException('Event is already being dispatched', 'InvalidStateError');
          s.dispatching = true; s.target = this; s.current = this; s.immediate = false;
          const snapshot = entries(this).filter(item => item.type === s.type);
          try {
            for (const item of snapshot) {
              if (item.removed) continue;
              if (item.once) remove(this, item);
              s.passive = item.passive;
              try { if (typeof item.callback === 'function') item.callback.call(this, event); else if (typeof item.callback.handleEvent === 'function') item.callback.handleEvent(event); }
              catch (_) { report(); }
              finally { s.passive = false; }
              if (s.immediate) break;
            }
          } finally { s.dispatching = false; s.current = null; s.immediate = false; }
          return !s.prevented;
        }
      };
    })
    """#)
    install?.call(withArguments: [report])
}

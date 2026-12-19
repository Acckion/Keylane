import Foundation

/// Isolated synchronous event dispatch with per-instance state.
enum MacOSNodeEvents {
    static let root = "node_modules/@keylane/node-events"
    static let file = MacOSExtensionBuild.File(path: root + "/index.js", body: Data(source.utf8))
    private static let source = #"""
class EventEmitter {
  constructor() { this.events = new Map(); this.maximum = undefined; }
  on(name, callback) {
    if (!this.events) this.events = new Map();
    if (!this.events.has(name)) this.events.set(name, []);
    this.events.get(name).push(callback); return this;
  }
  addListener(name, callback) { return this.on(name, callback); }
  prependListener(name, callback) {
    if (!this.events) this.events = new Map();
    if (!this.events.has(name)) this.events.set(name, []);
    this.events.get(name).unshift(callback); return this;
  }
  once(name, callback) {
    const self = this;
    function invoke(...args) { self.off(name, invoke); return callback.apply(self, args); }
    invoke.listener = callback;
    return this.on(name, invoke);
  }
  off(name, callback) {
    const entries = this.events?.get(name);
    if (!entries) return this;
    const index = entries.findIndex(entry => entry === callback || entry.listener === callback);
    if (index >= 0) entries.splice(index, 1);
    return this;
  }
  removeListener(name, callback) { return this.off(name, callback); }
  removeAllListeners(name) { if (name === undefined) this.events?.clear(); else this.events?.delete(name); return this; }
  emit(name, ...args) {
    const entries = this.events?.get(name);
    if (!entries?.length) return false;
    for (const callback of entries.slice()) callback.apply(this, args);
    return true;
  }
  listenerCount(name) { return this.events?.get(name)?.length ?? 0; }
  listeners(name) { return (this.events?.get(name) ?? []).slice(); }
  eventNames() { return this.events ? Array.from(this.events.keys()) : []; }
  setMaxListeners(count) { this.maximum = count; return this; }
  getMaxListeners() { return this.maximum ?? EventEmitter.defaultMaxListeners; }
}
EventEmitter.EventEmitter = EventEmitter;
EventEmitter.defaultMaxListeners = 10;
EventEmitter.setMaxListeners = () => {};
EventEmitter.addAbortListener = (signal, callback) => {
  signal.addEventListener('abort', callback);
  return { [Symbol.dispose]: () => signal.removeEventListener('abort', callback) };
};
EventEmitter.once = (emitter, name) => new Promise(resolve => emitter.once(name, (...values) => resolve(values)));
EventEmitter.on = (emitter, name, { signal } = {}) => {
  const buffered = [], pending = [];
  const listener = (...values) => { const next = pending.shift(); if (next) next({ value: values, done: false }); else buffered.push(values); };
  const stop = () => { emitter.off(name, listener); for (const resolve of pending.splice(0)) resolve({ done: true }); };
  emitter.on(name, listener);
  signal?.addEventListener('abort', stop, { once: true });
  return { [Symbol.asyncIterator]() { return this; },
    next() { if (buffered.length) return Promise.resolve({ value: buffered.shift(), done: false }); if (signal?.aborted) return Promise.resolve({ done: true }); return new Promise(resolve => pending.push(resolve)); },
    return() { stop(); return Promise.resolve({ done: true }); } };
};
module.exports = EventEmitter;
"""#
}

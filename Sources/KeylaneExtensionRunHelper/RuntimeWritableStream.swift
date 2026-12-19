import JavaScriptCore

/// Bounded in-process writable streams, with no access to host resources.
func installRuntimeWritableStream(in context: JSContext) {
    context.evaluateScript(#"""
// Bounded independently implemented WritableStream subset; see compatibility status.
(() => {
  if (typeof globalThis.WritableStream !== 'undefined') return;
  const streams = new WeakMap(), writers = new WeakMap(), controllers = new WeakMap();
  const MAX_ITEMS = 1024, MAX_BYTES = 256 * 1024;
  function deferred() {
    let resolve, reject;
    const d = { settled: false };
    d.promise = new Promise((yes, no) => {
      resolve = value => { if (!d.settled) { d.settled = true; yes(value); } };
      reject = reason => { if (!d.settled) { d.settled = true; no(reason); } };
    });
    d.resolve = resolve; d.reject = reject; d.promise.catch(() => {}); return d;
  }
  function resolved(value) { const d = deferred(); d.resolve(value); return d; }
  function rejected(error) { const d = deferred(); d.reject(error); return d; }
  function getStream(value) { const s = streams.get(value); if (!s) throw new TypeError('Invalid WritableStream'); return s; }
  function getWriter(value) { const w = writers.get(value); if (!w || !w.stream) throw new TypeError('Writer has no stream'); return w; }
  function byteCost(value) {
    if (typeof value === 'string') return value.length * 2;
    if (ArrayBuffer.isView(value)) return value.buffer.byteLength;
    if (value instanceof ArrayBuffer) return value.byteLength;
    if (value === null || ['undefined', 'number', 'boolean', 'bigint'].includes(typeof value)) return 16;
    // Objects remain caller-owned: retain only the reference, never traverse or clone.
    return 0;
  }
  function updateReady(s) {
    const w = s.writer; if (!w) return;
    if (s.status === 'errored' || s.status === 'aborting') { if (w.ready.settled) w.ready = rejected(s.error); else w.ready.reject(s.error); return; }
    if (s.status !== 'writable' || s.hwm - s.totalSize > 0) w.ready.resolve();
    else if (w.ready.settled) w.ready = deferred();
  }
  function rejectQueued(s, reason) {
    for (const item of s.queue.splice(0)) { item.done.reject(reason); if (!item.close) { s.queueSize--; s.retainedBytes -= item.bytes; s.totalSize -= item.size; } }
  }
  function errorStream(s, error) {
    if (s.status === 'errored' || s.status === 'closed' || s.status === 'aborting') return;
    s.status = 'errored'; s.error = error;
    rejectQueued(s, error); if (s.writer) { updateReady(s); s.writer.closed.reject(error); }
  }
  function pump(s) {
    if (!s.started || s.active || s.status === 'errored' || s.status === 'closed') return;
    if (s.status === 'aborting') {
      s.active = true;
      Promise.resolve().then(() => s.sink.abort?.(s.error)).then(
        () => { s.active = false; s.status = 'errored'; if (s.writer) s.writer.closed.reject(s.error); s.abortDone.resolve(); },
        e => { s.active = false; s.status = 'errored'; if (s.writer) s.writer.closed.reject(s.error); s.abortDone.reject(e); }
      ); return;
    }
    const item = s.queue.shift(); if (!item) return;
    s.active = true; s.activeClose = !!item.close;
    Promise.resolve().then(() => item.close ? s.sink.close?.() : s.sink.write?.(item.value, s.controller)).then(
      () => {
        s.active = false; s.activeClose = false;
        if (item.close && s.status === 'aborting') { s.status = 'closed'; item.done.resolve(); if (s.writer) s.writer.closed.resolve(); s.abortDone.resolve(); return; }
        if (!item.close) { s.queueSize--; s.retainedBytes -= item.bytes; s.totalSize -= item.size; }
        item.done.resolve();
        if (item.close && s.status === 'closing') { s.status = 'closed'; if (s.writer) s.writer.closed.resolve(); }
        updateReady(s); pump(s);
      },
      e => { s.active = false; s.activeClose = false; if (item.close && s.status === 'aborting') { s.status = 'errored'; item.done.reject(e); if (s.writer) s.writer.closed.reject(s.error); s.abortDone.reject(e); return; } if (!item.close) { s.queueSize--; s.retainedBytes -= item.bytes; s.totalSize -= item.size; } item.done.reject(e); errorStream(s, e); pump(s); }
    );
  }
  class Controller { get signal() { const s = controllers.get(this); if (!s) throw new TypeError('Invalid controller'); return s.abortController.signal; } error(reason) { const s = controllers.get(this); if (!s) throw new TypeError('Invalid controller'); errorStream(s, reason); } }
  class Writer {
    constructor(stream) {
      const s = getStream(stream); if (s.writer) throw new TypeError('WritableStream is locked');
      const w = { stream, s, ready: resolved(), closed: deferred() };
      writers.set(this, w); s.writer = w;
      if (s.status === 'closed') w.closed.resolve();
      else if (s.status === 'errored') { w.ready = rejected(s.error); w.closed.reject(s.error); }
      else if (s.status === 'aborting') { w.ready = rejected(s.error); }
      else updateReady(s);
    }
    get closed() { const w = writers.get(this); return w ? w.closed.promise : Promise.reject(new TypeError('Invalid writer')); }
    get ready() { const w = writers.get(this); return w ? w.ready.promise : Promise.reject(new TypeError('Invalid writer')); }
    get desiredSize() { const s = getWriter(this).s; return s.status === 'errored' || s.status === 'aborting' ? null : s.status === 'closed' ? 0 : s.hwm - s.totalSize; }
    write(value) {
      let s, bytes, size;
      try { s = getWriter(this).s; } catch (e) { return Promise.reject(e); }
      if (s.status !== 'writable') return Promise.reject(s.status === 'errored' || s.status === 'aborting' ? s.error : new TypeError('Stream is closing'));
      try { bytes = byteCost(value); size = s.size ? Number(s.size(value)) : 1; if (!Number.isFinite(size) || size < 0) throw new RangeError('Invalid chunk size'); } catch (e) { errorStream(s, e); return Promise.reject(e); }
      if (s.status !== 'writable') return Promise.reject(s.status === 'errored' || s.status === 'aborting' ? s.error : new TypeError('Stream is closing'));
      if (s.queueSize >= MAX_ITEMS || bytes > MAX_BYTES - s.retainedBytes) return Promise.reject(new RangeError('WritableStream retention limit exceeded'));
      const done = deferred(); s.queueSize++; s.totalSize += size; s.retainedBytes += bytes; s.queue.push({ value, bytes, size, done }); updateReady(s); pump(s); return done.promise;
    }
    close() { try { return close(getWriter(this).s); } catch (e) { return Promise.reject(e); } }
    abort(reason) { try { return abort(getWriter(this).s, reason); } catch (e) { return Promise.reject(e); } }
    releaseLock() {
      const w = writers.get(this); if (!w) throw new TypeError('Invalid writer'); if (!w.stream) return;
      const e = new TypeError('Writer has been released');
      if (w.ready.settled) w.ready = rejected(e); else w.ready.reject(e);
      if (w.closed.settled) w.closed = rejected(e); else w.closed.reject(e);
      w.s.writer = null; w.stream = null; w.s = null;
    }
  }
  function close(s) {
    if (s.status !== 'writable') return Promise.reject(s.status === 'errored' || s.status === 'aborting' ? s.error : new TypeError('Stream is closing'));
    s.status = 'closing'; const done = deferred(); s.queue.push({ close: true, done }); updateReady(s); pump(s); return done.promise;
  }
  function abort(s, reason) {
    if (s.status === 'closed') return Promise.resolve();
    if (s.status === 'aborting') return s.abortDone.promise;
    if (s.status === 'errored') return Promise.resolve();
    s.status = 'aborting'; s.error = reason; s.abortDone = deferred();
    s.abortController.abort(reason);
    // Do not count an in-flight item as queued; it remains retained until the sink settles.
    let queuedBytes = 0, queuedCount = 0, queuedSize = 0;
    for (const item of s.queue.splice(0)) { item.done.reject(reason); if (!item.close) { queuedCount++; queuedBytes += item.bytes; queuedSize += item.size; } }
    s.queueSize -= queuedCount; s.totalSize -= queuedSize; s.retainedBytes -= queuedBytes;
    if (s.writer) updateReady(s);
    pump(s); return s.abortDone.promise;
  }
  globalThis.WritableStream = class WritableStream {
    constructor(sink = {}, strategy = {}) {
      if (sink == null || typeof sink !== 'object') throw new TypeError('Invalid sink');
      if (strategy == null || typeof strategy !== 'object') throw new TypeError('Invalid queuing strategy');
      if (strategy.size !== undefined && typeof strategy.size !== 'function') throw new TypeError('size must be a function');
      const hwm = strategy.highWaterMark === undefined ? 1 : Number(strategy.highWaterMark);
      if (!Number.isFinite(hwm) || hwm < 0 || hwm > MAX_ITEMS) throw new RangeError('Invalid highWaterMark');
      const s = { sink, hwm, size: strategy.size, status: 'writable', queue: [], queueSize: 0, totalSize: 0, retainedBytes: 0, started: false, active: false, writer: null };
      s.abortController = new AbortController();
      s.controller = new Controller(); controllers.set(s.controller, s); streams.set(this, s);
      // Synchronous start errors propagate from the constructor, as in native streams.
      const started = sink.start?.(s.controller);
      Promise.resolve(started).then(() => { s.started = true; pump(s); }, e => { s.started = true; errorStream(s, e); pump(s); });
    }
    get locked() { return !!getStream(this).writer; }
    getWriter() { return new Writer(this); }
    close() { const s = getStream(this); return s.writer ? Promise.reject(new TypeError('Stream is locked')) : close(s); }
    abort(reason) { const s = getStream(this); return s.writer ? Promise.reject(new TypeError('Stream is locked')) : abort(s, reason); }
  };
})();

"""#)
}

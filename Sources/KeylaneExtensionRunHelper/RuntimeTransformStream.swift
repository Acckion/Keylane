import JavaScriptCore

/// In-process TransformStream built on the runtime's readable and writable streams.
func installRuntimeTransformStream(in context: JSContext) {
    context.evaluateScript(#"""
(() => {
  if (typeof globalThis.TransformStream !== 'undefined') return;
  const controllerState = new WeakMap();
  const controllerFor = c => { const s = controllerState.get(c); if (!s) throw new TypeError('Invalid TransformStream controller'); return s; };
  class TransformStreamDefaultController {
    get desiredSize() { const s = controllerFor(this); return s.readable.desiredSize; }
    enqueue(chunk) {
      const s = controllerFor(this); if (s.ended) throw new TypeError('TransformStream is not readable');
      try { s.readable.enqueue(chunk); } catch (error) { s.fail(error); throw error; }
    }
    error(reason) { controllerFor(this).fail(reason); }
    terminate() {
      const s = controllerFor(this); if (s.ended) return;
      s.ended = true;
      try { s.readable.close(); } finally { s.rejectWritable(new TypeError('TransformStream terminated')); }
    }
  }
  globalThis.TransformStream = class TransformStream {
    constructor(transformer = {}, writableStrategy = {}, readableStrategy = {}) {
      if (transformer == null || typeof transformer !== 'object') throw new TypeError('Invalid transformer');
      for (const name of ['start','transform','flush']) if (transformer[name] !== undefined && typeof transformer[name] !== 'function') throw new TypeError('Invalid transformer callback');
      if (transformer.readableType !== undefined || transformer.writableType !== undefined) throw new RangeError('Unsupported transform type');
      let readable, writable, blocked = true, wake, writableController;
      let failed = false, failure;
      const controller = new TransformStreamDefaultController();
      const release = () => { blocked = false; if (wake) { const resolve = wake; wake = undefined; resolve(); } };
      const rejectWritable = error => { if (!failed) { failed = true; failure = error; } if (writableController) writableController.error(failure); release(); };
      const s = { readable: null, ended: false, rejectWritable,
        fail(error) { if (!s.ended) { s.ended = true; try { s.readable.error(error); } catch (_) {} } rejectWritable(error); }
      };
      controllerState.set(controller, s);
      readable = new ReadableStream({
        start(c) { s.readable = c; blocked = !(c.desiredSize > 0); },
        pull() { release(); },
        cancel(reason) { s.ended = true; rejectWritable(reason); }
      }, readableStrategy);
      writable = new WritableStream({
        start(c) {
          writableController = c;
          if (c.signal) c.signal.addEventListener('abort', () => {
            const reason = c.signal.reason; if (!s.ended) { s.ended = true; try { s.readable.error(reason); } catch (_) {} }
            if (!failed) { failed = true; failure = reason; } release();
          }, { once: true });
          let start;
          try { start = transformer.start?.call(transformer, controller); }
          catch (error) { s.fail(error); throw error; }
          return Promise.resolve(start).catch(error => { s.fail(error); throw error; });
        },
        async write(chunk) {
          if (blocked && !failed) await new Promise(resolve => { wake = resolve; });
          if (failed) throw failure;
          try {
            if (transformer.transform) await transformer.transform.call(transformer, chunk, controller);
            else controller.enqueue(chunk);
            if (failed) throw failure;
            if (s.readable.desiredSize <= 0) blocked = true;
          } catch (error) { s.fail(error); throw error; }
        },
        async close() {
          if (failed) throw failure;
          try {
            if (transformer.flush) await transformer.flush.call(transformer, controller);
            if (failed) throw failure;
            if (!s.ended) { s.ended = true; s.readable.close(); }
          } catch (error) { s.fail(error); throw error; }
        },
        abort(reason) { s.fail(reason); }
      }, writableStrategy);
      this.readable = readable; this.writable = writable;
    }
  };
})();
"""#)
}

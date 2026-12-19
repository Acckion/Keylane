import Foundation

/// In-process stream composition over the reviewed readable and writable adapters.
enum MacOSNodeStream {
    static let root = "node_modules/@keylane/node-stream"
    static let indexFile = MacOSExtensionBuild.File(path: root + "/index.js", body: Data(indexSource.utf8))
    static let promisesFile = MacOSExtensionBuild.File(path: root + "/promises.js", body: Data(promisesSource.utf8))
    static func indexFile(for semantics: MacOSNodeSemantics) -> MacOSExtensionBuild.File {
        #if KEYLANE_LOCAL_STORE_TEST
        if semantics == .tinycast {
            return .init(path: indexFile.path, body: Data((indexSource + "\n" + eventCompletion).utf8))
        }
        #endif
        return indexFile
    }

    #if KEYLANE_LOCAL_STORE_TEST
    // Only replace the public completion hooks. Pipeline still uses the private
    // side-aware implementation and its cleanup function.
    private static let eventCompletion = #"""
function eventFinished(source, callback) {
  let pending = true;
  for (const event of ["error", "close", "finish", "end"]) {
    source.on(event, value => {
      if (!pending) return;
      pending = false;
      const complete = callback;
      callback = undefined;
      complete?.(event === "error" ? value ?? null : null);
    });
  }
}

function eventFinishedPromise(source) {
  return new Promise((resolve, reject) => {
    eventFinished(source, reason => {
      if (reason) reject(reason);
      else resolve();
    });
  });
}

Stream.finished = eventFinished;
Stream.promises = Object.freeze({ pipeline: pipelinePromise, finished: eventFinishedPromise });
"""#
    #endif

    static let indexSource = #"""
const { Stream: BaseStream, Readable: BaseReadable, initializeReadableReceiver } = require("./readable.js");
const { Writable: BaseWritable, initializeWritableReceiver, Duplex: BaseDuplex, Transform: BaseTransform, PassThrough: BasePassThrough, initializeTransformReceiver } = require("./writable.js");

function initializeEvents(receiver) {
  if (!Object.hasOwn(receiver, "events")) receiver.events = new Map();
}
const Stream = new Proxy(BaseStream, { apply(_target, receiver) {
  if (receiver == null) throw new TypeError("Stream requires a receiver");
  // A fresh base constructor resets listeners without replacing the subclass receiver.
  Object.defineProperties(receiver, {
    events: { value: new Map(), configurable: true, enumerable: true, writable: true },
    maximum: { value: undefined, configurable: true, enumerable: true, writable: true }
  });
} });
const Writable = new Proxy(BaseWritable, { apply(_target, receiver, args) {
  if (receiver == null) throw new TypeError("Writable requires a receiver");
  initializeEvents(receiver); initializeWritableReceiver(receiver, args[0]);
} });

function callable(target, initialize) {
  return new Proxy(target, { apply(_target, receiver, args) {
    if (receiver == null) throw new TypeError("Stream requires a receiver");
    initializeEvents(receiver); initialize(receiver, args[0]);
  } });
}
const Readable = callable(BaseReadable, initializeReadableReceiver);
const Duplex = callable(BaseDuplex, (receiver, options) => { initializeReadableReceiver(receiver, options); initializeWritableReceiver(receiver, options); });
const Transform = callable(BaseTransform, (receiver, options) => { initializeReadableReceiver(receiver, options); initializeWritableReceiver(receiver, options); initializeTransformReceiver(receiver, options); });
const PassThrough = callable(BasePassThrough, (receiver, options) => { initializeReadableReceiver(receiver, options); initializeWritableReceiver(receiver, options); initializeTransformReceiver(receiver, options); });

// Acquire locks only after validating stream options. Share one in-flight pull
// between read(), resume() and listeners, including when both halves are active.
function bridge(Type, options, source, sink, iterator) {
  let reader, writer, pending = false, ended = false;
  function releaseRead() { const r = reader; reader = undefined; r?.releaseLock(); }
  function releaseWrite() { const w = writer; writer = undefined; w?.releaseLock(); }
  const hooks = {
    destroy(error, done) {
      const tasks = [];
      if (reader) tasks.push(Promise.resolve().then(() => reader?.cancel(error)).finally(releaseRead));
      if (writer) tasks.push(Promise.resolve().then(() => writer?.abort(error)).finally(releaseWrite));
      if (iterator && !ended) tasks.push(Promise.resolve().then(() => iterator.return?.()));
      Promise.allSettled(tasks).then(() => done(error));
    }
  };
  if (source || iterator) hooks.read = function() {
    if (pending || ended) return;
    pending = true;
    Promise.resolve().then(() => {
      if (this.destroyed) return;
      return iterator ? iterator.next() : reader.read();
    }).then(result => {
      pending = false;
      if (this.destroyed) return;
      if (result.done) { ended = true; releaseRead(); this.push(null); return; }
      if (result.value === null) throw new TypeError('Invalid null stream chunk');
      this.push(result.value);
      // An empty byte chunk or incomplete UTF-8 sequence produced no readable event.
      if (!this.destroyed && !this.readableLength && !this.readableObjectMode) this.read(0);
    }).catch(error => this.destroy(error));
  };
  if (sink) {
    hooks.write = (chunk, _, done) => writer.write(chunk).then(() => done(), done);
    hooks.final = done => writer.close().then(() => { releaseWrite(); done(); }, done);
  }
  const stream = new Type({ ...options, ...hooks });
  if (source) reader = source.getReader();
  try { if (sink) writer = sink.getWriter(); }
  catch (error) { releaseRead(); throw error; }
  return stream;
}
Readable.from = (input, options) => {
  const items = typeof input === 'string' || input instanceof Uint8Array ? [input] : input;
  const cursor = items[Symbol.asyncIterator]?.() ?? items[Symbol.iterator]();
  return bridge(Readable, { objectMode: true, ...options }, null, null, cursor);
};
Readable.fromWeb = (source, options) => bridge(Readable, options, source ?? {}, null);
Writable.fromWeb = (sink, options) => bridge(Writable, options, null, sink ?? {});
Duplex.fromWeb = (pair, options) => bridge(Duplex, options, pair.readable ?? {}, pair.writable ?? {});

Readable.prototype[Symbol.asyncIterator] = async function* () {
  let failure, wake;
  const signal = () => wake?.();
  const fail = error => { failure = error; signal(); };
  this.on('readable', signal).on('end', signal).on('error', fail).on('close', signal);
  try {
    while (true) {
      if (failure) throw failure;
      if (this.readableEnded || this.destroyed) return;
      const ready = new Promise(resolve => { wake = resolve; });
      const value = this.read();
      if (value !== null) yield value;
      else await ready;
    }
  } finally {
    this.removeListener('readable', signal).removeListener('end', signal);
    this.removeListener('error', fail).removeListener('close', signal);
    if (!this.readableEnded && !this.destroyed) this.destroy();
  }
};
Readable.toWeb = input => {
  const cursor = input[Symbol.asyncIterator]();
  return new ReadableStream({
    async pull(controller) {
      const result = await cursor.next();
      if (result.done) controller.close();
      else controller.enqueue(result.value);
    },
    cancel(reason) {
      input.destroy(reason);
      return cursor.return();
    }
  });
};

function invalid(message) { return new TypeError(message); }
function premature() { const error = new Error("Premature close"); error.code = "ERR_STREAM_PREMATURE_CLOSE"; return error; }
function listen(stream, event, callback) { stream.on(event, callback); return () => stream.removeListener(event, callback); }
function finished(stream, options, callback) {
  if (typeof options === "function") { callback = options; options = {}; }
  if (options === undefined) options = {};
  const signal = options?.signal;
  if (!options || typeof options !== "object" || Array.isArray(options) ||
      (signal !== undefined && (typeof signal?.aborted !== "boolean" ||
       typeof signal.addEventListener !== "function" || typeof signal.removeEventListener !== "function"))) {
    throw Object.assign(invalid("Invalid finished options"), { code: "ERR_INVALID_ARG_TYPE" });
  }
  if (!stream || typeof stream.on !== "function" || typeof callback !== "function") throw invalid("Expected a stream and callback");
  let reading = options.readable !== false && (typeof stream.read === "function" || stream.readable === true || stream.readableEnded === true || !!stream._readableState);
  let writing = options.writable !== false && (typeof stream.write === "function" || stream.writable === true || stream.writableFinished === true || !!stream._writableState);
  let readDone = !reading || stream.readableEnded === true;
  let writeDone = !writing || stream.writableFinished === true;
  let settled = false;
  const removes = [];
  const detach = () => { while (removes.length) removes.pop()(); };
  const cleanup = () => { settled = true; detach(); };
  const unsubscribe = () => signal?.removeEventListener("abort", abort);
  const settle = error => {
    if (settled) return;
    settled = true;
    unsubscribe();
    callback.call(stream, error || null);
  };
  const abort = () => {
    if (settled || !signal.aborted) return;
    detach();
    settle(Object.assign(new Error("The operation was aborted"), {
      name: "AbortError", code: "ABORT_ERR", cause: signal.reason
    }));
  };
  if (signal) {
    if (signal.aborted) { Promise.resolve().then(abort); return cleanup; }
    signal.addEventListener("abort", abort);
    removes.push(unsubscribe);
  }
  const check = () => { if (readDone && writeDone) settle(null); };
  if (options.error !== false) removes.push(listen(stream, "error", settle));
  removes.push(listen(stream, "end", () => { readDone = true; check(); }));
  removes.push(listen(stream, "finish", () => { writeDone = true; check(); }));
  removes.push(listen(stream, "close", () => { if (!readDone || !writeDone) settle(premature()); else settle(null); }));
  if (stream.destroyed && (!readDone || !writeDone)) Promise.resolve().then(() => settle(premature()));
  // An event-only source has no side flags to indicate completion.
  else if (readDone && writeDone && (reading || writing || stream.closed === true ||
           options.readable === false || options.writable === false)) Promise.resolve().then(check);
  return cleanup;
}
function runPipeline(stages, callback) {
  if (stages.length === 1 && Array.isArray(stages[0])) stages = stages[0];
  if (stages.length < 2 || stages.some(s => !s || typeof s.on !== "function" || typeof s.pipe !== "function" && s !== stages[stages.length - 1])) throw invalid("Expected at least two streams");
  let settled = false;
  const remove = [];
  const done = error => {
    if (settled) return;
    settled = true;
    if (error) for (const stage of stages) { try { stage.destroy?.(); } catch (_) {} }
    while (remove.length) remove.pop()();
    callback(error || null);
  };
  for (const stage of stages) remove.push(listen(stage, "error", done));
  for (let i = 0; i < stages.length; i++) {
    const opts = { readable: i < stages.length - 1, writable: i > 0 };
    remove.push(finished(stages[i], opts, error => { if (error) done(error); else if (i === stages.length - 1) done(null); }));
  }
  try { for (let i = 0; i < stages.length - 1 && !settled; i++) stages[i].pipe(stages[i + 1]); }
  catch (error) { done(error); }
  return stages[stages.length - 1];
}
function pipeline(...stages) {
  const callback = stages.pop();
  if (typeof callback !== "function") throw invalid("Pipeline callback is required");
  return runPipeline(stages, callback);
}
function pipelinePromise(...stages) { return new Promise((resolve, reject) => runPipeline(stages, error => error ? reject(error) : resolve())); }
function finishedPromise(stream, options) {
  const cleanup = options?.cleanup;
  if (cleanup !== undefined && typeof cleanup !== "boolean") {
    throw Object.assign(invalid("Expected boolean cleanup"), { code: "ERR_INVALID_ARG_TYPE" });
  }
  return new Promise((resolve, reject) => {
    if (typeof options === "function") throw Object.assign(invalid("Invalid options"), { code: "ERR_INVALID_ARG_TYPE" });
    const cancel = finished(stream, options, error => {
      if (cleanup) cancel();
      if (error) reject(error); else resolve();
    });
  });
}
function getDefaultHighWaterMark(objectMode) { return objectMode ? 16 : 16 * 1024; }
const promises = Object.freeze({ pipeline: pipelinePromise, finished: finishedPromise });
Object.assign(Stream, { Stream, Readable, Writable, Duplex, Transform, PassThrough, pipeline, finished, promises, getDefaultHighWaterMark });
module.exports = Stream;
"""#
    static let promisesSource = #"""
module.exports = require("./index.js").promises;
"""#
}

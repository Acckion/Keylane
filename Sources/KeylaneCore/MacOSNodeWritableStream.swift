import Foundation

/// Bounded writable side of the isolated Node stream adapter.
enum MacOSNodeWritableStream {
    static let file = MacOSExtensionBuild.File(path: "node_modules/@keylane/node-stream/writable.js", body: Data(source.utf8))
    private static let source = #"""
import { Stream, Readable } from './readable.js';
import { Buffer } from '@keylane/node-buffer/index.js';
const defer = fn => Promise.resolve().then(fn);
const MAX_BYTES = 256 * 1024, MAX_WRITES = 1024;
const writeStates = new WeakMap();
function fail(code, text) { const e = new Error(text); e.code = code; return e; }
function init(self, options) {
  options ||= {};
  const objectMode = !!(options.writableObjectMode ?? options.objectMode);
  const hwm = options.writableHighWaterMark ?? options.highWaterMark ?? (objectMode ? 16 : 16384);
  if (!Number.isInteger(hwm) || hwm < 0 || hwm > (objectMode ? MAX_WRITES : MAX_BYTES)) throw new RangeError('Invalid highWaterMark');
  writeStates.set(self, { objectMode, hwm, queue: [], length: 0, total: 0, writes: 0, corked: 0, active: false, ended: false, finished: false, needDrain: false, finalizing: false, dead: false, endCallbacks: [] });
  // ws inspects these flags during shutdown. Keep queue contents and limits private.
  const state = writeStates.get(self);
  Object.defineProperty(self, '_writableState', { value: Object.freeze({
    get finished() { return state.finished; },
    get needDrain() { return state.needDrain; },
    get errorEmitted() { return state.errorEmitted === true; },
    get length() { return state.length; }
  }) });
  if (typeof options.write === 'function') self._write = options.write;
  if (typeof options.final === 'function') self._final = options.final;
  if (typeof options.destroy === 'function') self._destroy = options.destroy;
}
// Aggregate codecs may finish their bounded write synchronously. Keep other
// streams deferred, including writes queued while corked.
export function useInlineCodecWrites(stream) {
  writeStates.get(stream).inlineCodec = true;
}
function completeWrite(state, action) {
  if (state.inlineCodec && !state.queue.length) action();
  else defer(action);
}
const methods = {
  write(chunk, encoding, callback) {
    if (typeof encoding === 'function') { callback = encoding; encoding = undefined; }
    if (callback !== undefined && typeof callback !== 'function') throw new TypeError('callback must be a function');
    const s = writeStates.get(this);
    if (s.ended || s.dead || this.destroyed) { const e = fail('ERR_STREAM_WRITE_AFTER_END', 'write after end'); if (callback) defer(() => callback(e)); return false; }
    if (chunk === null || (!s.objectMode && typeof chunk !== 'string' && !(chunk instanceof Uint8Array))) throw new TypeError('Invalid stream chunk');
    let value = chunk;
    if (!s.objectMode && typeof chunk === 'string') { if (chunk.length > MAX_BYTES - s.total) { const e = fail('ERR_BUFFER_TOO_LARGE', 'Stream input limit exceeded'); if (callback) defer(() => callback(e)); this.destroy(e); return false; } value = Buffer.from(chunk, encoding || 'utf8'); }
    const size = s.objectMode ? 1 : value.byteLength;
    if (++s.writes > MAX_WRITES || size > MAX_BYTES - s.total || s.queue.length >= MAX_WRITES) {
      const e = fail('ERR_BUFFER_TOO_LARGE', 'Stream input limit exceeded');
      if (callback) defer(() => callback(e)); this.destroy(e); return false;
    }
    s.total += size; s.length += size;
    s.queue.push({ value, encoding: s.objectMode ? (encoding || 'utf8') : 'buffer', callback, size });
    const result = s.length < s.hwm; if (!result) s.needDrain = true;
    this._pumpWrites(); return result;
  },
  cork() { if (!writeStates.get(this).dead) writeStates.get(this).corked++; },
  uncork() { if (writeStates.get(this).corked) writeStates.get(this).corked--; this._pumpWrites(); },
  end(chunk, encoding, callback) {
    if (typeof chunk === 'function') { callback = chunk; chunk = undefined; }
    else if (typeof encoding === 'function') { callback = encoding; encoding = undefined; }
    const s = writeStates.get(this);
    if (callback !== undefined && typeof callback !== 'function') throw new TypeError('callback must be a function');
    if (s.dead || this.destroyed) { if (callback) defer(() => callback(s.deadReason || fail('ERR_STREAM_DESTROYED', 'Stream destroyed'))); return this; }
    if (chunk !== undefined && chunk !== null) this.write(chunk, encoding);
    if (s.dead || this.destroyed) { if (callback) defer(() => callback(s.deadReason || fail('ERR_STREAM_DESTROYED', 'Stream destroyed'))); return this; }
    if (callback !== undefined) { if (s.finished) defer(() => callback()); else s.endCallbacks.push(callback); }
    s.ended = true; s.corked = 0; this._pumpWrites(); return this;
  },
  _pumpWrites() {
    const s = writeStates.get(this);
    if (s.active || s.dead || s.corked) return;
    if (s.queue.length) {
      const entry = s.queue.shift(); s.active = true; s.current = entry; let called = false;
      const done = error => { if (called) return; called = true; completeWrite(s, () => {
        if (!s.inlineCodec) s.active = false;
        try { if (s.current === entry) { s.current = undefined; s.length -= entry.size; if (entry.callback) entry.callback(error || null); } }
        finally {
          if (s.inlineCodec) s.active = false;
          if (!s.dead) {
            if (error) this.destroy(error);
            else {
              if (s.needDrain && s.length === 0 && !s.ended) {
                s.needDrain = false;
                // A pipe pauses only after write() returns false.
                if (s.inlineCodec) defer(() => { if (!s.dead) this.emit('drain'); });
                else this.emit('drain');
              }
              this._pumpWrites();
            }
          }
        }
      }); };
      try { this._write(entry.value, entry.encoding, done); } catch (e) { if (s.inlineCodec && called) throw e; done(e); }
    } else if (s.ended && !s.finalizing && !s.finished) {
      s.finalizing = true; let called = false;
      const done = error => { if (called) return; called = true; completeWrite(s, () => {
        if (s.dead) return;
        if (error) { this.destroy(error); return; }
        s.finished = true; this.emit('finish'); for (const cb of s.endCallbacks.splice(0)) cb();
      }); };
      try { this._final(done); } catch (e) { if (s.inlineCodec && called) throw e; done(e); }
    }
  },
  _write(chunk, encoding, callback) { callback(fail('ERR_METHOD_NOT_IMPLEMENTED', '_write is not implemented')); },
  _final(callback) { callback(); }
};
function stopWrites(self, error) {
  const s = writeStates.get(self); if (!s || s.dead) return;
  s.dead = true; const reason = error || fail('ERR_STREAM_DESTROYED', 'Stream destroyed'); s.deadReason = reason;
  if (s.current) { const entry = s.current; s.current = undefined; s.length -= entry.size; if (entry.callback) defer(() => entry.callback(reason)); }
  for (const entry of s.queue.splice(0)) { s.length -= entry.size; if (entry.callback) defer(() => entry.callback(reason)); }
  for (const cb of s.endCallbacks.splice(0)) defer(() => cb(reason));
}
function install(proto) { for (const [key, value] of Object.entries(methods)) Object.defineProperty(proto, key, { value, writable: true, configurable: true });
  for (const [key, get] of Object.entries({ writable() { return !writeStates.get(this).dead && !writeStates.get(this).ended && !this.destroyed; }, writableLength() { return writeStates.get(this).length; }, writableHighWaterMark() { return writeStates.get(this).hwm; }, writableEnded() { return writeStates.get(this).ended; }, writableFinished() { return writeStates.get(this).finished; }, writableNeedDrain() { return writeStates.get(this).needDrain; }, writableCorked() { return writeStates.get(this).corked; }, writableObjectMode() { return writeStates.get(this).objectMode; } })) Object.defineProperty(proto, key, { get, configurable: true }); }
export function initializeWritableReceiver(receiver, options) {
  if (!writeStates.has(receiver)) init(receiver, options);
}
export class Writable extends Stream {
  constructor(options) { super(options); initializeWritableReceiver(this, options); }
  get destroyed() { return writeStates.get(this)?.dead === true; }
  destroy(error) { if (this.destroyed) return this; stopWrites(this, error); let done = false; const finish = err => { if (done) return; done = true; defer(() => { if (err) { writeStates.get(this).errorEmitted = true; this.emit('error', err); } this.emit('close'); }); }; try { this._destroy(error || null, finish); } catch (e) { finish(e); } return this; }
  _destroy(error, callback) { callback(error); }
}
install(Writable.prototype);
export class Duplex extends Readable { constructor(options) { super(options); initializeWritableReceiver(this, options); } destroy(error) { stopWrites(this, error); return super.destroy(error); } }
install(Duplex.prototype);
const transformStates = new WeakSet();
export function initializeTransformReceiver(receiver, options = {}) { if (transformStates.has(receiver)) return; transformStates.add(receiver); if (typeof options.transform === 'function') receiver._transform = options.transform; if (typeof options.flush === 'function') receiver._flush = options.flush; }
export class Transform extends Duplex {
  constructor(options = {}) { super(options); initializeTransformReceiver(this, options); }
  _write(chunk, encoding, callback) { let called = false; this._transform(chunk, encoding, (error, output) => { if (called) return; called = true; if (!error && output !== undefined && output !== null) this.push(output); callback(error); }); }
  _transform(chunk, encoding, callback) { callback(null, chunk); }
  _flush(callback) { callback(null); }
  _final(callback) { let called = false; const done = (error, output) => { if (called) return; called = true; if (!error && output != null) this.push(output); if (!error) this.push(null); callback(error); }; if (this._flush) this._flush(done); else done(); }
}
export class PassThrough extends Transform { _transform(chunk, encoding, callback) { callback(null, chunk); } }
"""#
}

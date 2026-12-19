import Foundation

/// Bounded read side for the reviewed Node stream compatibility module.
enum MacOSNodeReadableStream {
    static let file = MacOSExtensionBuild.File(path: "node_modules/@keylane/node-stream/readable.js", body: Data(source.utf8))
    private static let source = #"""
import EventEmitter from '@keylane/node-events/index.js';
import { Buffer } from '@keylane/node-buffer/index.js';
import { StringDecoder } from '@keylane/node-string-decoder/index.js';
const defer = fn => Promise.resolve().then(fn);
const MAX_BYTES = 256 * 1024, MAX_CHUNKS = 1024;
function failure(code, message) { const e = new Error(message); e.code = code; return e; }
function streamEncoding(value) {
  if (!Buffer.isEncoding(value)) throw failure('ERR_UNKNOWN_ENCODING', 'Unsupported encoding');
  const name = value.toLowerCase().replace(/[-_]/g, '');
  return name === 'ucs2' ? 'utf16le' : name === 'binary' ? 'latin1' : name;
}
function streamDecoder(name) {
  let pending = new Uint8Array(0); const decoder = name === 'utf8' ? new StringDecoder(name) : null;
  return { name, decode(bytes = new Uint8Array(0), options = {}) {
    const all = new Uint8Array(pending.length + bytes.length); all.set(pending); all.set(bytes, pending.length);
    let cut = all.length;
    if (options.stream && (name === 'base64' || name === 'base64url')) {
      cut -= cut % 3;
    } else if (options.stream && name === 'utf16le') {
      cut -= cut % 2;
      // A leading surrogate belongs with the next UTF-16 code unit.
      if (cut && (all[cut - 1] & 0xfc) === 0xd8) cut -= 2;
    } else if (options.stream && cut && decoder) {
      let start = cut - 1; while (start > 0 && (all[start] & 192) === 128 && cut - start < 4) start--;
      const lead = all[start], need = lead >= 194 && lead <= 223 ? 2 : lead >= 224 && lead <= 239 ? 3 : lead >= 240 && lead <= 244 ? 4 : 0;
      if (need && cut - start < need) cut = start;
    }
    pending = all.slice(cut);
    if (!cut) return '';
    const part = all.subarray(0, cut);
    return decoder ? decoder.write(part) : Buffer.from(part).toString(name);
  }};
}
export class Stream extends EventEmitter {}
const readStates = new WeakMap();
export function closeCodecAfterEnd(stream) {
  readStates.get(stream).closeAfterEnd = true;
}
const schedule = Symbol('schedule'), pump = Symbol('pump'), request = Symbol('request'), finish = Symbol('finish'), take = Symbol('take');
export function initializeReadableReceiver(receiver, options = {}) {
  if (readStates.has(receiver)) return;
  readStates.set(receiver, {autoDestroy: options.autoDestroy !== false, queue: [], length: 0, ended: false, endSent: false, destroyed: false, flowing: null, scheduled: false, reading: false, pipes: new Map(), decoder: undefined});
  try {
    configureReadable(receiver, options);
  } catch (error) { readStates.delete(receiver); throw error; }
}
function configureReadable(receiver, options) {
    receiver.readableObjectMode = !!(options.readableObjectMode ?? options.objectMode);
    const mark = options.highWaterMark ?? (receiver.readableObjectMode ? 16 : 16384);
    if (!Number.isInteger(mark) || mark < 0 || mark > (receiver.readableObjectMode ? MAX_CHUNKS : MAX_BYTES)) throw new RangeError('Invalid highWaterMark');
    receiver.readableHighWaterMark = mark;
    if (options.read !== undefined) { if (typeof options.read !== 'function') throw new TypeError('Invalid read'); receiver._read = options.read; }
    if (options.destroy !== undefined) { if (typeof options.destroy !== 'function') throw new TypeError('Invalid destroy'); receiver._destroy = options.destroy; }
    if (options.encoding) receiver.setEncoding(options.encoding);
  }
export class Readable extends Stream {
  constructor(options = {}) { super(); initializeReadableReceiver(this, options); }
  get readable() { return !readStates.get(this).destroyed && !readStates.get(this).endSent; }
  get readableEncoding() { return readStates.get(this).decoder?.name ?? null; }
  get readableEnded() { return readStates.get(this).endSent; }
  get readableFlowing() { return readStates.get(this).flowing; }
  get readableLength() { return readStates.get(this).length; }
  get destroyed() { return readStates.get(this).destroyed; }
  _read() {}
  _destroy(err, callback) { callback(err); }
  [schedule]() {
    if (readStates.get(this).scheduled || readStates.get(this).destroyed) return;
    readStates.get(this).scheduled = true;
    defer(() => { readStates.get(this).scheduled = false; this[pump](); });
  }
  [pump]() {
    if (readStates.get(this).destroyed) return;
    while (readStates.get(this).flowing && readStates.get(this).queue.length && !readStates.get(this).destroyed) {
      const value = this[take](); this.emit('data', value);
    }
    const state = readStates.get(this);
    if (state.destroyed) return;
    // A listener added after push must still see buffered data. Defer notification
    // so a synchronous producer cannot recursively re-enter a readable handler.
    if (state.queue.length && this.listenerCount('readable')) this.emit('readable');
    if (state.destroyed || state.queue.length) return;
    if (state.ended) this[finish]();
    else if (state.flowing || this.listenerCount('readable')) this[request]();
  }
  [request]() {
    const state = readStates.get(this);
    if (state.reading || state.ended || state.destroyed) return;
    // Async producers complete a request with push(), not by returning from _read.
    state.reading = true;
    try { this._read(this.readableHighWaterMark); } catch (err) { this.destroy(err); }
  }
  [finish]() {
    const state = readStates.get(this);
    if (state.endSent) return;
    state.endSent = true;
    this.emit('end');
    // A duplex still owns the writable side. Its finalizer manages teardown.
    if (state.closeAfterEnd || (state.autoDestroy && this.writableEnded === undefined)) this.destroy();
  }
  [take]() { const item = readStates.get(this).queue.shift(); readStates.get(this).length -= item.size; return item.value; }
  push(chunk, encoding) {
    readStates.get(this).reading = false;
    if (readStates.get(this).destroyed) return false;
    if (readStates.get(this).ended) { this.destroy(failure('ERR_STREAM_PUSH_AFTER_EOF', 'push after EOF')); return false; }
    if (chunk === null) {
      const state = readStates.get(this);
      const tail = state.decoder?.decode();
      if (tail) {
        if (state.length + tail.length > MAX_BYTES || state.queue.length >= MAX_CHUNKS) {
          this.destroy(failure('ERR_STREAM_CHUNK_LIMIT', 'Readable queue limit exceeded')); return false;
        }
        state.queue.push({ value: tail, size: tail.length });
        state.length += tail.length;
      }
      readStates.get(this).ended = true; this[schedule](); return false;
    }
    let value = chunk, size = 1;
    if (!this.readableObjectMode) {
      let bytes;
      if (typeof chunk === 'string') {
        try { bytes = Buffer.from(chunk, encoding ? streamEncoding(encoding) : 'utf8'); }
        catch (error) {
          this.destroy(error instanceof RangeError ? failure('ERR_BUFFER_TOO_LARGE', 'Readable limit exceeded') : error);
          return false;
        }
      } else if (chunk instanceof ArrayBuffer) bytes = new Uint8Array(chunk);
      else if (ArrayBuffer.isView(chunk)) bytes = new Uint8Array(chunk.buffer, chunk.byteOffset, chunk.byteLength);
      else { this.destroy(new TypeError('Invalid readable chunk')); return false; }
      if (bytes.byteLength > MAX_BYTES - readStates.get(this).length) { this.destroy(failure('ERR_BUFFER_TOO_LARGE', 'Readable limit exceeded')); return false; }
      value = readStates.get(this).decoder ? readStates.get(this).decoder.decode(bytes, { stream: true }) : Buffer.from(bytes);
      size = value.length;
      if (!size) {
        // An incomplete character consumed bytes but did not produce a queue item.
        if (bytes.byteLength) this[schedule]();
        return readStates.get(this).length < this.readableHighWaterMark;
      }
    }
    if (readStates.get(this).queue.length >= MAX_CHUNKS || readStates.get(this).length + size > (this.readableObjectMode ? MAX_CHUNKS : MAX_BYTES)) { this.destroy(failure('ERR_STREAM_CHUNK_LIMIT', 'Readable queue limit exceeded')); return false; }
    readStates.get(this).queue.push({ value, size }); readStates.get(this).length += size;
    this[schedule]();
    return readStates.get(this).length < this.readableHighWaterMark;
  }
  read(size) {
    if (readStates.get(this).destroyed) return null;
    if (size !== undefined && typeof size !== 'number') throw new TypeError('Invalid read size');
    if (size !== undefined && (!Number.isFinite(size) || size > (this.readableObjectMode ? MAX_CHUNKS : MAX_BYTES))) throw new RangeError('Read size exceeds stream limit');
    if (size !== undefined) size = Math.floor(size);
    if (size !== undefined && size <= 0) {
      if (size === 0) { if (readStates.get(this).ended && !readStates.get(this).queue.length) this[schedule](); else this[request](); }
      return null;
    }
    const needed = this.readableObjectMode ? 1 : size;
    if (!readStates.get(this).ended && (!readStates.get(this).queue.length || (needed !== undefined && readStates.get(this).length < needed))) this[request]();
    if (readStates.get(this).destroyed) return null;
    if (!readStates.get(this).queue.length) { if (readStates.get(this).ended) this[schedule](); return null; }
    if (needed !== undefined && readStates.get(this).length < needed && !readStates.get(this).ended) return null;
    if (this.readableObjectMode || size === undefined) {
      const result = this[take]();
      if (this.listenerCount('readable') || (readStates.get(this).ended && !readStates.get(this).queue.length)) this[schedule]();
      return result;
    }
    let remaining = Math.min(needed === undefined ? readStates.get(this).length : needed, readStates.get(this).length);
    const parts = []; const total = remaining;
    while (remaining) {
      const value = this[take]();
      if (value.length <= remaining) { parts.push(value); remaining -= value.length; }
      else {
        parts.push(value.slice(0, remaining));
        const tail = value.slice(remaining);
        readStates.get(this).queue.unshift({value: tail, size: tail.length}); readStates.get(this).length += tail.length;
        remaining = 0;
      }
    }
    const result = readStates.get(this).decoder ? parts.join('') : Buffer.concat(parts, total);
    if (this.listenerCount('readable') || (readStates.get(this).ended && !readStates.get(this).queue.length)) this[schedule]();
    return result;
  }
  setEncoding(encoding) {
    if (this.readableObjectMode) throw new Error('setEncoding requires a byte stream');
    const name = streamEncoding(encoding), state = readStates.get(this);
    if (state.decoder?.name === name) return this;
    const decoder = streamDecoder(name), converted = [];
    if (state.decoder) {
      // Queued strings have already been decoded. Finish the previous codec
      // before switching so its partial bytes cannot enter a different codec.
      const tail = state.decoder.decode();
      if (tail) {
        if (state.length + tail.length > MAX_BYTES) {
          this.destroy(failure('ERR_BUFFER_TOO_LARGE', 'Readable limit exceeded')); return this;
        }
        const last = state.queue[state.queue.length - 1];
        if (last) { last.value += tail; last.size += tail.length; }
        else state.queue.push({ value: tail, size: tail.length });
        state.length += tail.length;
      }
      state.decoder = decoder;
      return this;
    }
    let length = 0;
    for (const item of readStates.get(this).queue) {
      const value = decoder.decode(item.value, { stream: true });
      if (value) { converted.push({ value, size: value.length }); length += value.length; }
    }
    if (readStates.get(this).ended) {
      const value = decoder.decode();
      if (value) {
        if (converted.length) { const last = converted[converted.length - 1]; last.value += value; last.size += value.length; }
        else converted.push({ value, size: value.length });
        length += value.length;
      }
    }
    if (length > MAX_BYTES) throw failure('ERR_BUFFER_TOO_LARGE', 'Readable limit exceeded');
    readStates.get(this).decoder = decoder; readStates.get(this).queue = converted; readStates.get(this).length = length;
    return this;
  }
  on(name, callback) { super.on(name, callback); if (name === 'data') this.resume(); else if (name === 'readable') this[schedule](); return this; }
  resume() { if (!readStates.get(this).destroyed) { readStates.get(this).flowing = true; this.emit('resume'); this[schedule](); } return this; }
  pause() { if (!readStates.get(this).destroyed) { readStates.get(this).flowing = false; this.emit('pause'); } return this; }
  isPaused() { return readStates.get(this).flowing === false; }
  pipe(destination, options = {}) {
    if (!destination || typeof destination.write !== 'function') throw new TypeError('Invalid pipe destination');
    if (readStates.get(this).pipes.has(destination)) return destination;
    const pipes = readStates.get(this).pipes;
    const data = value => {
      if (destination.write(value) === false && pipes.get(destination) === binding) {
        binding.waiting = true;
        this.pause();
      }
    };
    const drain = () => {
      if (pipes.get(destination) !== binding || !binding.waiting) return;
      binding.waiting = false;
      for (const pipe of pipes.values()) if (pipe.waiting) return;
      this.resume();
    };
    const end = () => { if (options.end !== false && typeof destination.end === 'function') destination.end(); this.unpipe(destination); };
    const close = () => this.unpipe(destination);
    const fail = error => {
      if (pipes.get(destination) !== binding || destination.destroyed) return;
      this.unpipe(destination);
      destination.destroy?.(error);
    };
    const binding = {data, drain, end, close, fail, waiting: false};
    pipes.set(destination, binding);
    this.on('data', data); this.once('end', end); this.on('error', fail);
    if (typeof destination.on === 'function') { destination.on('drain', drain); destination.on('close', close); }
    if (typeof destination.emit === 'function') destination.emit('pipe', this);
    return destination;
  }
  unpipe(destination) {
    const pipes = readStates.get(this).pipes;
    let released = false;
    for (const [dest, listeners] of pipes) {
      if (destination && dest !== destination) continue;
      this.off('data', listeners.data); this.off('end', listeners.end); this.off('error', listeners.fail);
      if (typeof dest.off === 'function') { dest.off('drain', listeners.drain); dest.off('close', listeners.close); }
      released ||= listeners.waiting;
      pipes.delete(dest); if (typeof dest.emit === 'function') dest.emit('unpipe', this);
    }
    if (!pipes.size && !this.listenerCount('data')) this.pause();
    else if (released && !Array.from(pipes.values()).some(pipe => pipe.waiting)) this.resume();
    return this;
  }
  destroy(reason) {
    if (readStates.get(this).destroyed) return this;
    readStates.get(this).destroyed = true; readStates.get(this).queue = []; readStates.get(this).length = 0;
    let called = false;
    const complete = err => {
      if (called) return;
      called = true;
      const notify = () => {
        try { if (err) this.emit('error', err); }
        finally { this.unpipe(); this.emit('close'); }
      };
      const state = readStates.get(this);
      if (state.closeAfterEnd && state.endSent && !err) notify();
      else defer(notify);
    };
    try { this._destroy(reason ?? null, complete); } catch (err) { complete(err); }
    return this;
  }
}
"""#
}

import Foundation

/// Bounded zlib convenience functions and aggregate streams; tuning and Brotli are not provided.
enum MacOSNodeZlib {
    static let root = "node_modules/@keylane/node-zlib"
    static let file = MacOSExtensionBuild.File(path: root + "/index.js", body: Data(source.utf8))
    static func file(for semantics: MacOSNodeSemantics) -> MacOSExtensionBuild.File {
        #if KEYLANE_LOCAL_STORE_TEST
        if semantics == .tinycast {
            return .init(path: file.path, body: Data(("const firstOnly = true;\n" + implementation).utf8))
        }
        #endif
        return file
    }

    private static let source = "const firstOnly = false;\n" + implementation
    private static let implementation = #"""
import { Buffer } from '@keylane/node-buffer/index.js';
import { closeCodecAfterEnd } from '@keylane/node-stream/readable.js';
import { Transform, useInlineCodecWrites } from '@keylane/node-stream/writable.js';
const inputLimit = 256 * 1024, outputLimit = 256 * 1024;
const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
function failure(code, message) { const e = new Error(message); e.code = code; return e; }
function validateOptions(options, method) {
  if (options == null) return;
  if (typeof options !== 'object' || Array.isArray(options)) throw new TypeError('Invalid zlib options');
  if (firstOnly && method === 'gunzip' &&
      Object.keys(options).every(k => ['level', 'chunkSize', 'strategy', 'memLevel'].includes(k))) return;
  if (Object.keys(options).length !== 0) throw failure('ERR_ZLIB_OPTIONS_UNSUPPORTED', 'zlib options are not supported');
}
function inputBytes(value, method) {
  const trial = firstOnly && method === 'gunzip';
  if (trial && ArrayBuffer.isView(value) && !(value instanceof Uint8Array))
    throw new TypeError('gunzip expects a byte array');
  if (trial && value && typeof value === 'object' &&
      !(value instanceof ArrayBuffer) && !ArrayBuffer.isView(value)) {
    const array = Array.isArray(value) ? value : value.type === 'Buffer' ? value.data : undefined;
    if (Array.isArray(array)) {
      // Bound both the declared length and the actual number of yielded bytes.
      const length = array.length;
      if (!Number.isSafeInteger(length) || length < 0 || length > inputLimit)
        throw failure('ERR_BUFFER_TOO_LARGE', 'zlib input exceeds limit');
      const iterator = array[Symbol.iterator];
      if (iterator != null) {
        // Read the iterator getter once. Finish collecting before numeric conversion.
        const items = Object.create(null);
        let count = 0;
        for (const item of { [Symbol.iterator]: () => Reflect.apply(iterator, array, []) }) {
          if (count >= inputLimit)
            throw failure('ERR_BUFFER_TOO_LARGE', 'zlib input exceeds limit');
          items[count++] = item;
        }
        const bytes = new Uint8Array(count);
        for (let i = 0; i < count; i++) bytes[i] = items[i];
        return bytes;
      }
      const result = new Uint8Array(length);
      for (let index = 0; index < length; index++) result[index] = array[index];
      return result;
    }
  }
  let bytes;
  if (typeof value === 'string') {
    if (value.length > inputLimit) throw failure('ERR_BUFFER_TOO_LARGE', 'zlib input exceeds limit');
    bytes = new TextEncoder().encode(value);
  } else if (value instanceof ArrayBuffer) bytes = new Uint8Array(value);
  else if (ArrayBuffer.isView(value)) bytes = new Uint8Array(value.buffer, value.byteOffset, value.byteLength);
  else throw new TypeError('zlib input must be a string, ArrayBuffer or byte view');
  if (bytes.byteLength > inputLimit) throw failure('ERR_BUFFER_TOO_LARGE', 'zlib input exceeds limit');
  return bytes;
}
function encode64(bytes) { return Buffer.from(bytes).toString('base64'); }
function decode64(encoded) {
  if (typeof encoded !== 'string' || encoded.length % 4 !== 0)
    throw failure('ERR_ZLIB_INVALID_RESPONSE', 'Invalid zlib response');
  if (encoded.length > Math.ceil(outputLimit / 3) * 4)
    throw failure('ERR_BUFFER_TOO_LARGE', 'zlib output exceeds Buffer limit');
  const padding = encoded.endsWith('==') ? 2 : encoded.endsWith('=') ? 1 : 0;
  const size = encoded.length / 4 * 3 - padding;
  if (size > outputLimit) throw failure('ERR_BUFFER_TOO_LARGE', 'zlib output exceeds Buffer limit');
  for (let i = 0; i < encoded.length - padding; i++) {
    if (alphabet.indexOf(encoded[i]) < 0) throw failure('ERR_ZLIB_INVALID_RESPONSE', 'Invalid zlib response');
  }
  for (let i = encoded.length - padding; i < encoded.length; i++) {
    if (encoded[i] !== '=') throw failure('ERR_ZLIB_INVALID_RESPONSE', 'Invalid zlib response');
  }
  const bytes = new Uint8Array(size);
  for (let i=0, j=0; i<encoded.length; i+=4) {
    const bits=(alphabet.indexOf(encoded[i])<<18)|(alphabet.indexOf(encoded[i+1])<<12)|
      ((encoded[i+2]==='='?0:alphabet.indexOf(encoded[i+2]))<<6)|(encoded[i+3]==='='?0:alphabet.indexOf(encoded[i+3]));
    if(j<size)bytes[j++]=(bits>>16)&255; if(j<size)bytes[j++]=(bits>>8)&255; if(j<size)bytes[j++]=bits&255;
  }
  return Buffer.from(bytes);
}
function perform(method, bytes) {
  const call = globalThis.keylane?.zlib;
  if (typeof call !== 'function') throw failure('ERR_ZLIB_UNAVAILABLE', 'zlib backend unavailable');
  let reply;
  try { reply = JSON.parse(call(method, encode64(bytes))); }
  catch { throw failure('ERR_ZLIB_INVALID_RESPONSE', 'Invalid zlib response'); }
  if (!reply || typeof reply !== 'object') throw failure('ERR_ZLIB_INVALID_RESPONSE', 'Invalid zlib response');
  if (typeof reply.code === 'string') throw failure(reply.code, 'zlib operation failed');
  // Validate the full response before projecting a single gzip member.
  const output = decode64(reply.data);
  if (!firstOnly || method !== 'gunzip' || reply.firstMemberSize === undefined) return output;
  const end = reply.firstMemberSize;
  if (!Number.isSafeInteger(end) || end < 0 || end > output.length)
    throw failure('ERR_ZLIB_INVALID_RESPONSE', 'Invalid gzip member size');
  return Buffer.from(output.subarray(0, end));
}
function synchronous(method) { return (input, options) => { validateOptions(options, method); return perform(method, inputBytes(input, method)); }; }
function asynchronous(method) { return (input, options, callback) => {
  if (firstOnly && method === 'gunzip') {
    if (typeof options === 'function' && callback === undefined) { callback = options; options = undefined; }
    validateOptions(options, method);
    // Resolve the codec now, but deliver either result on the next microtask.
    let value, error = null;
    try { value = perform(method, inputBytes(input, method)); } catch (e) { error = e; }
    if (typeof callback === 'function') Promise.resolve().then(() => callback(error, value));
    return;
  }
  if (typeof options === 'function') { callback = options; options = undefined; }
  if (typeof callback !== 'function') throw new TypeError('zlib callback must be a function');
  validateOptions(options);
  const bytes = new Uint8Array(inputBytes(input, method));
  Promise.resolve().then(() => {
    let value, error;
    try { value = perform(method, bytes); } catch (e) { error = e; }
    callback(error ?? null, value);
  });
}; }
export const gzipSync = synchronous('gzip'), gunzipSync = synchronous('gunzip');
export const deflateSync = synchronous('deflate'), inflateSync = synchronous('inflate');
export const deflateRawSync = synchronous('deflateRaw'), inflateRawSync = synchronous('inflateRaw');
export const gzip = asynchronous('gzip'), gunzip = asynchronous('gunzip');
export const deflate = asynchronous('deflate'), inflate = asynchronous('inflate');
export const deflateRaw = asynchronous('deflateRaw'), inflateRaw = asynchronous('inflateRaw');
class AggregateZlib extends Transform {
  #method; #chunks = []; #size = 0; #writes = 0;
  constructor(method) {
    super();
    this.#method = method;
    if (firstOnly && method === 'gunzip') {
      useInlineCodecWrites(this);
      closeCodecAfterEnd(this);
      return;
    }
    // Wait for consumption, including pipe end handlers, before releasing the stream.
    this.once('end', () => Promise.resolve().then(() => {
      if (this.readableEnded && this.writableFinished && !this.destroyed) this.destroy();
    }));
  }
  write(chunk, encoding, callback) {
    if (typeof encoding === 'function') { callback = encoding; encoding = undefined; }
    if (callback !== undefined && typeof callback !== 'function') throw new TypeError('Invalid write callback');
    if (this.destroyed || this.writableEnded) return super.write(chunk, encoding, callback);
    try {
      if (++this.#writes > 1024) throw failure('ERR_STREAM_CHUNK_LIMIT', 'Too many stream chunks');
      if (typeof chunk === 'string' && encoding != null && encoding !== 'utf8' && encoding !== 'utf-8') throw failure('ERR_UNKNOWN_ENCODING', 'Unsupported stream encoding');
      const bytes = inputBytes(chunk, this.#method);
      if (bytes.length > inputLimit - this.#size) throw failure('ERR_BUFFER_TOO_LARGE', 'Stream input exceeds limit');
      this.#size += bytes.length;
      return super.write(new Uint8Array(bytes), callback);
    } catch (error) {
      if (callback) Promise.resolve().then(() => callback(error));
      this.destroy(error); return false;
    }
  }
  end(chunk, encoding, callback) {
    if (firstOnly && this.#method === 'gunzip') {
      if (typeof chunk === 'function') { callback = chunk; chunk = undefined; }
      else if (typeof encoding === 'function') { callback = encoding; encoding = undefined; }
      if (typeof callback === 'function') {
        const done = callback;
        callback = error => done(error ?? null);
      }
    }
    return super.end(chunk, encoding, callback);
  }
  _transform(chunk, encoding, callback) { this.#chunks.push(chunk); callback(); }
  _final(callback) {
    let output;
    try { const input = new Uint8Array(this.#size); let at = 0; for (const part of this.#chunks) { input.set(part, at); at += part.length; }
      this.#chunks = []; this.#size = 0; output = perform(this.#method, input);
    } catch (error) { this.#chunks = []; this.#size = 0; callback(error); return; }
    if (firstOnly && this.#method === 'gunzip') {
      // Queue readable delivery before end() returns. The pump runs after finish.
      this.push(output);
      this.push(null);
      callback();
      return;
    }
    callback();
    Promise.resolve().then(() => { if (!this.destroyed) { this.push(output); this.push(null); } });
  }
  _destroy(error, callback) { this.#chunks = []; this.#size = 0; callback(error); }
}
function stream(method, options) {
  // Aggregate codecs accept advisory tuning hints without changing their fixed budgets.
  // Keep rejecting semantic options such as dictionaries and maxOutputLength.
  if (options && typeof options === 'object' && !Array.isArray(options)) {
    const hints = ['level', 'chunkSize', 'strategy', 'memLevel'];
    if (Object.keys(options).every(key => hints.includes(key))) return new AggregateZlib(method);
  }
  validateOptions(options);
  return new AggregateZlib(method);
}
export const createGzip = options => stream('gzip', options), createGunzip = options => stream('gunzip', options);
export const createDeflate = options => stream('deflate', options), createInflate = options => stream('inflate', options);
export const createDeflateRaw = options => stream('deflateRaw', options), createInflateRaw = options => stream('inflateRaw', options);
export default Object.freeze({ gzipSync, gunzipSync, deflateSync, inflateSync, deflateRawSync, inflateRawSync,
  gzip, gunzip, deflate, inflate, deflateRaw, inflateRaw,
  createGzip, createGunzip, createDeflate, createInflate, createDeflateRaw, createInflateRaw });
"""#
}

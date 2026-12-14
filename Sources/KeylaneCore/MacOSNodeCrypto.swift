import Foundation

/// Secure randomness and bounded digest operations for reviewed JS runtimes.
enum MacOSNodeCrypto {
    static let root = "node_modules/@keylane/node-crypto"
    static let file = MacOSExtensionBuild.File(path: root + "/index.js", body: Data(source.utf8))
    static func file(for semantics: MacOSNodeSemantics) -> MacOSExtensionBuild.File {
        #if KEYLANE_LOCAL_STORE_TEST
        if semantics == .tinycast {
            return .init(path: file.path, body: Data(("const tinycastCrypto = true;\n" + implementation).utf8))
        }
        #endif
        return file
    }
    private static let source = "const tinycastCrypto = false;\n" + implementation
    private static let implementation = #"""
import { Buffer } from '@keylane/node-buffer/index.js';
export function randomUUID() {
  const generate = globalThis.keylane?.randomUUID;
  if (typeof generate !== 'function') throw new Error('Secure UUID generation is unavailable');
  const value = generate();
  if (typeof value !== 'string') throw new Error('Secure UUID generation failed');
  return value;
}
const nativeRandomLimit = 256 * 1024;
const trialLimit = 1024 * 1024;
const maxRandomBytes = tinycastCrypto ? trialLimit : nativeRandomLimit;
function integer(value, label) {
  if (typeof value !== 'number') throw new TypeError(label + ' must be a number');
  if (!Number.isSafeInteger(value)) throw new RangeError(label + ' must be a safe integer');
  return value;
}
function randomData(size) {
  // Finish all native draws before exposing any bytes to the caller's view.
  if (size <= nativeRandomLimit) return randomBlock(size);
  const result = Buffer.alloc(size);
  for (let start = 0; start < size; start += nativeRandomLimit) {
    result.set(randomBlock(Math.min(nativeRandomLimit, size - start)), start);
  }
  return result;
}
function randomBlock(size) {
  const fn = globalThis.keylane?.secureRandomBase64;
  if (typeof fn !== 'function') throw new Error('Secure random generation unavailable');
  const encoded = fn(size);
  if (typeof encoded !== 'string' || encoded.length !== Math.ceil(size / 3) * 4) throw new Error('Secure random generation failed');
  // Buffer bounds string input separately from decoded bytes. Split only at
  // terminal-safe base64 quantum boundaries without weakening that policy.
  const result = Buffer.alloc(size);
  const quantumWindow = 64 * 1024;
  let offset = 0;
  for (let start = 0; start < encoded.length; start += quantumWindow) {
    const bytes = Buffer.from(encoded.slice(start, start + quantumWindow), 'base64');
    result.set(bytes, offset);
    offset += bytes.length;
  }
  if (offset !== size) throw new Error('Invalid secure random result');
  return result;
}
export function randomBytes(size, callback) {
  if (tinycastCrypto) {
    // Coerce primitive sizes without wrapping oversized requests into a smaller allocation.
    if (typeof size === 'string' && size.length > 64) throw new RangeError('Invalid size');
    if (size === null || ['string', 'number', 'boolean', 'undefined'].includes(typeof size)) {
      const count = Number(size);
      if (count > maxRandomBytes) throw new RangeError('Invalid size');
      size = count > 0 ? Math.trunc(count) : 0;
    }
    if (!callback) callback = undefined;
  }
  size = integer(size, 'size'); if (size < 0 || size > maxRandomBytes) throw new RangeError('Invalid size');
  if (callback !== undefined && typeof callback !== 'function') throw new TypeError('Invalid callback');
  if (callback === undefined) return randomData(size);
  let bytes, failure = null; try { bytes = randomData(size); } catch (error) {
    if (tinycastCrypto) throw error;
    failure = error;
  }
  queueMicrotask(() => callback(failure, bytes));
}
export function randomFillSync(target, offset = 0, size) {
  if (!ArrayBuffer.isView(target)) throw new TypeError('Expected an ArrayBuffer view');
  const bytes = comparisonView(target);
  let length;
  try { length = typedLength.call(target); }
  catch (_) {
    if (tinycastCrypto) throw new TypeError('Expected a typed array');
    length = bytes.length; // DataView uses byte offsets.
  }
  const unit = length === 0 ? 1 : bytes.length / length;
  offset = integer(offset, 'offset'); if (offset < 0 || offset > length) throw new RangeError('Invalid offset');
  size = size === undefined ? length - offset : integer(size, 'size');
  if (size < 0 || size > length - offset || size * unit > maxRandomBytes) throw new RangeError('Invalid size');
  if (tinycastCrypto) {
    // Validate ranges above, then fill the entire typed window with one byte per element.
    if (bytes.length > maxRandomBytes) throw new RangeError('Invalid size');
    Uint8Array.prototype.set.call(target, randomData(length));
    return target;
  }
  const data = randomData(size * unit);
  bytes.set(data, offset * unit);
  return target;
}
export function randomInt(min, max, callback) {
  if (typeof max === 'function') { callback = max; max = undefined; }
  if (max === undefined) { max = min; min = 0; }
  if (!Number.isSafeInteger(min) || !Number.isSafeInteger(max)) throw new TypeError('Expected safe integer bounds');
  const range = max - min, space = 2 ** 48;
  if (!Number.isSafeInteger(range) || range <= 0 || range >= space) throw new RangeError('Invalid range');
  if (callback !== undefined && typeof callback !== 'function') throw new TypeError('Invalid callback');
  function draw() {
    const ceiling = Math.floor(space / range) * range;
    for (let attempt = 0; attempt < 128; attempt++) {
      const bytes = randomData(6); let n = 0; for (const byte of bytes) n = n * 256 + byte;
      if (n < ceiling) return min + n % range;
    }
    throw new Error('Secure random rejection limit exceeded');
  }
  if (callback === undefined) return draw();
  let value, failure = null; try { value = draw(); } catch (error) { failure = error; }
  queueMicrotask(() => callback(failure, value));
}

const maxHashBytes = 256 * 1024;
const maxHmacBytes = tinycastCrypto ? trialLimit : maxHashBytes;
const algorithms = ["md5", "sha1", "sha256", "sha384", "sha512"];
export function getHashes() { return algorithms.slice(); }
function asBytes(value, encoding, hmac = false) {
  if (typeof value === "string") {
    const mode = String(encoding || "utf8").toLowerCase().replace(/[-_]/g, "");
    const limit = hmac ? maxHmacBytes : maxHashBytes;
    // Preserve large valid hex/base64 inputs whose decoded output is within budget.
    if (mode === "hex" && value.length > maxHashBytes) {
      if (value.length > limit * 2) throw new RangeError("Digest input exceeds budget");
      if (tinycastCrypto && hmac) value = value.replace(/[^0-9a-f]/gi, "");
      const out = [];
      for (let i = 0; i + 1 < value.length && /^[0-9a-f]{2}$/i.test(value.slice(i, i + 2)); i += 2) out.push(parseInt(value.slice(i, i + 2), 16));
      return Uint8Array.from(out);
    }
    if ((mode === "base64" || mode === "base64url") && value.length > maxHashBytes) {
      if (value.length > limit * 2) throw new RangeError("Digest input exceeds budget");
      let clean = "";
      for (const c of value) { if (c === "=") break; if (/[A-Za-z0-9+/_-]/.test(c)) clean += c; }
      if (Math.floor(clean.length * 3 / 4) > limit) throw new RangeError("Digest input exceeds budget");
      const parts = []; let total = 0;
      for (let i = 0; i < clean.length; i += 65536) { const part = Buffer.from(clean.slice(i, i + 65536), mode); total += part.length; parts.push(part); }
      return Buffer.concat(parts, total);
    }
    const bytes = Buffer.from(value, mode);
    if (bytes.byteLength > limit) throw new RangeError("Digest input exceeds budget");
    return bytes;
  }
  if (ArrayBuffer.isView(value) || value instanceof ArrayBuffer) return comparisonView(value);
  throw new TypeError("Expected a string or byte view");
}
const hexPairs = Array.from({length: 256}, (_, i) => i.toString(16).padStart(2, "0"));
function toHex(bytes) {
  const parts = [];
  for (let i = 0; i < bytes.length; i += 16384) {
    parts.push(Array.from(bytes.subarray(i, i + 16384), x => hexPairs[x]).join(""));
  }
  return parts.join("");
}
const pbkdfDigests = Object.freeze({ sha1: 20, sha224: 28, sha256: 32, sha384: 48, sha512: 64 });
function cryptoFailure(Type, code, message) { const error = new Type(message); error.code = code; return error; }
export function pbkdf2Sync(password, salt, iterations, keylen, digest) {
  // Snapshot each input before inspecting the next one: array accessors may mutate views.
  const pass = toHex(cryptoInput(password, undefined, 65536));
  const seasoning = toHex(cryptoInput(salt, undefined, 65536));
  if (typeof iterations !== 'number' || typeof keylen !== 'number') throw cryptoFailure(TypeError, 'ERR_INVALID_ARG_TYPE', 'Expected numeric PBKDF2 arguments');
  if (!Number.isInteger(iterations) || iterations < 1 || iterations > 1000000 || !Number.isInteger(keylen) || keylen < 0 || keylen > 65536) throw cryptoFailure(RangeError, 'ERR_OUT_OF_RANGE', 'PBKDF2 arguments exceed limits');
  if (typeof digest !== 'string') throw cryptoFailure(TypeError, 'ERR_INVALID_ARG_TYPE', 'Expected digest string');
  const name = digest.toLowerCase().replace(/-/g, ''), block = Object.hasOwn(pbkdfDigests, name) ? pbkdfDigests[name] : undefined;
  if (!block) throw cryptoFailure(TypeError, 'ERR_CRYPTO_INVALID_DIGEST', 'Invalid digest');
  if (Math.ceil(keylen / block) * iterations > 1000000) throw cryptoFailure(RangeError, 'ERR_OUT_OF_RANGE', 'PBKDF2 work limit exceeded');
  const derive = globalThis.keylane?.pbkdf2Hex;
  if (typeof derive !== 'function') throw new Error('PBKDF2 backend unavailable');
  const hex = derive(name, pass, seasoning, iterations, keylen);
  if (typeof hex !== 'string' || hex.length !== keylen * 2 || !/^[0-9a-f]*$/.test(hex)) throw new Error('PBKDF2 failed');
  return Buffer.from(hex, 'hex');
}
export function pbkdf2(password, salt, iterations, keylen, digest, callback) {
  if (typeof callback !== 'function') throw cryptoFailure(TypeError, 'ERR_INVALID_ARG_TYPE', 'Expected callback');
  const key = pbkdf2Sync(password, salt, iterations, keylen, digest);
  queueMicrotask(() => callback(null, key));
}

function cryptoInput(value, encoding, limit, hmac = false) {
  if (typeof value === 'string' || ArrayBuffer.isView(value) || value instanceof ArrayBuffer) {
    const bytes = asBytes(value, encoding, hmac);
    if (bytes.byteLength > limit) throw new RangeError('Crypto input exceeds budget');
    return bytes;
  }
  const array = Array.isArray(value) ? value : value?.type === "Buffer" ? value.data : null;
  if (!Array.isArray(array)) throw new TypeError("Expected text or bytes");
  if (tinycastCrypto && hmac) return iterableBytes(array, limit);
  const size = array.length;
  if (!Number.isSafeInteger(size) || size < 0 || size > limit) throw new RangeError("Crypto input exceeds budget");
  const bytes = new Uint8Array(size);
  for (let i = 0; i < size; ++i) bytes[i] = array[i];
  return bytes;
}
function trialHmacEncoding(encoding) {
  const name = String(encoding || "utf8").toLowerCase();
  return /^(?:base64(?:url)?|hex|latin1|binary|ascii|utf-?16le|ucs-?2)$/.test(name) ? name : "utf8";
}
function makeDigest(algorithm, key) {
  const trialHmac = tinycastCrypto && key !== undefined;
  const budget = trialHmac ? maxHmacBytes : maxHashBytes;
  const name = String(algorithm).toLowerCase().replace(/-/g, "");
  const chunks = [];
  let size = 0;
  return {
    update(value, encoding) {
      if (trialHmac && typeof value === "string") encoding = trialHmacEncoding(encoding);
      const bytes = cryptoInput(value, encoding, budget - size, key !== undefined);
      if (bytes.byteLength > budget - size) throw new RangeError("Digest input exceeds budget");
      if (trialHmac && !bytes.byteLength) return this;
      if (trialHmac && chunks.length >= 65536) throw new RangeError("Too many digest chunks");
      // Trial HMAC observes subsequent writes to a raw ArrayBuffer only.
      // Pin its original window so growth cannot bypass the input budget.
      if (trialHmac && !ArrayBuffer.isView(value) && value instanceof ArrayBuffer) {
        if (bytes.byteLength) chunks.push(new Uint8Array(value, 0, bytes.byteLength));
      } else {
        chunks.push(toHex(bytes));
      }
      size += bytes.byteLength;
      return this;
    },
    digest(encoding) {
      if (!algorithms.includes(name)) throw cryptoFailure(Error, "ENOSYS", "Unsupported digest: " + name);
      const unkeyed = key === undefined || (trialHmac && key === "");
      const fn = unkeyed ? globalThis.keylane?.digestHex : globalThis.keylane?.hmacHex;
      if (typeof fn !== "function") throw new Error("Digest backend unavailable");
      const input = trialHmac
        ? chunks.map(chunk => typeof chunk === "string" ? chunk : toHex(chunk)).join("")
        : chunks.join("");
      const hex = unkeyed ? fn(name, input) : fn(name, input, key);
      if (typeof hex !== "string") throw new Error("Digest failed");
      const bytes = Buffer.from(hex, "hex");
      if (trialHmac && encoding) encoding = trialHmacEncoding(encoding);
      return encoding ? bytes.toString(encoding) : bytes;
    }
  };
}
export function createHash(algorithm) { return makeDigest(algorithm, undefined); }
export function createHmac(algorithm, key) {
  // Only the trial shim reproduces Tinycast’s empty-key digest behavior.
  const bytes = cryptoInput(key, undefined, tinycastCrypto ? trialLimit : 64 * 1024, true);
  return makeDigest(algorithm, toHex(bytes));
}
const cipherStates = new WeakMap(), maxCipherBytes = 256 * 1024;
function cipherState(value) { const state = cipherStates.get(value); if (!state) throw new TypeError('Invalid cipher receiver'); return state; }
function cipherBytes(value, encoding) {
  return Buffer.from(cryptoInput(value, encoding, maxCipherBytes));
}
function cipherBase64(value) { return Buffer.from(value).toString('base64'); }
function cipherDecode(text) {
  if (typeof text !== 'string' || text.length > Math.ceil(maxCipherBytes / 3) * 4) throw new Error('Invalid cipher response');
  const parts = []; let total = 0;
  for (let i = 0; i < text.length; i += 65536) { const part = Buffer.from(text.slice(i, i + 65536), 'base64'); total += part.length; if (total > maxCipherBytes) throw new RangeError('Cipher output limit exceeded'); parts.push(part); }
  return Buffer.concat(parts, total);
}
function requireOpen(state) { if (state.done) throw cryptoFailure(Error, 'ERR_CRYPTO_INVALID_STATE', 'Invalid state'); }
class BufferedCipher {
  constructor(algorithm, key, iv, options, decrypt) {
    const name = String(algorithm).toLowerCase().replace(/^aes(128|192|256)$/, 'aes-$1-cbc');
    const match = /^aes-(128|192|256)-(cbc|ecb|gcm)$/.exec(name);
    if (!match) throw cryptoFailure(Error, 'ERR_CRYPTO_UNKNOWN_CIPHER', 'Unknown cipher');
    const secret = cipherBytes(key), nonce = iv == null ? Buffer.alloc(0) : cipherBytes(iv);
    if (secret.length !== Number(match[1]) / 8) throw cryptoFailure(RangeError, 'ERR_CRYPTO_INVALID_KEYLEN', 'Invalid key length');
    if ((match[2] === 'gcm' && (nonce.length < 12 || nonce.length > 1024)) || (match[2] === 'cbc' && nonce.length !== 16) || (match[2] === 'ecb' && nonce.length !== 0)) throw cryptoFailure(TypeError, 'ERR_CRYPTO_INVALID_IV', 'Invalid initialization vector');
    if (match[2] === 'gcm' && (options?.authTagLength ?? 16) !== 16) throw cryptoFailure(TypeError, 'ERR_CRYPTO_INVALID_AUTH_TAG', 'Invalid authentication tag length');
    cipherStates.set(this, { mode: match[2], key: secret, iv: nonce, decrypt, padding: true, chunks: [], aad: [], size: 0, aadSize: 0, tag: null, done: false });
  }
  update(data, inputEncoding, outputEncoding) {
    const state = cipherState(this); requireOpen(state); const part = cipherBytes(data, inputEncoding);
    if (state.chunks.length >= 1024 || part.length > maxCipherBytes - state.size - state.aadSize) throw new RangeError('Cipher input limit exceeded');
    state.size += part.length; state.chunks.push(part);
    return outputEncoding ? '' : Buffer.alloc(0);
  }
  setAutoPadding(value = true) { const state = cipherState(this); requireOpen(state); state.padding = !!value; return this; }
  setAAD(value) {
    const state = cipherState(this); requireOpen(state); if (state.mode !== 'gcm') throw cryptoFailure(Error, 'ERR_CRYPTO_INVALID_STATE', 'Invalid state');
    const part = cipherBytes(value); if (state.aad.length >= 1024 || part.length > maxCipherBytes - state.size - state.aadSize) throw new RangeError('Cipher input limit exceeded');
    state.aadSize += part.length; state.aad.push(part); return this;
  }
  setAuthTag(value, encoding) {
    const state = cipherState(this); requireOpen(state); if (state.mode !== 'gcm' || !state.decrypt) throw cryptoFailure(Error, 'ERR_CRYPTO_INVALID_STATE', 'Invalid state');
    const tag = cipherBytes(value, encoding); if (tag.length !== 16) throw cryptoFailure(TypeError, 'ERR_CRYPTO_INVALID_AUTH_TAG', 'Invalid authentication tag length'); state.tag = tag; return this;
  }
  getAuthTag() {
    const state = cipherState(this); if (state.mode !== 'gcm' || state.decrypt || !state.tag) throw cryptoFailure(Error, 'ERR_CRYPTO_INVALID_STATE', 'Invalid state');
    return Buffer.from(state.tag);
  }
  final(outputEncoding) {
    const state = cipherState(this); requireOpen(state); state.done = true;
    if (state.mode === 'gcm' && state.decrypt && !state.tag) throw new Error('Unsupported state or unable to authenticate data');
    const backend = globalThis.keylane?.aesCipher; if (typeof backend !== 'function') throw new Error('AES backend unavailable');
    const payload = { mode: state.mode, decrypt: state.decrypt, key: cipherBase64(state.key), iv: cipherBase64(state.iv), data: cipherBase64(Buffer.concat(state.chunks, state.size)), aad: cipherBase64(Buffer.concat(state.aad, state.aadSize)), tag: state.tag ? cipherBase64(state.tag) : null, padding: state.padding };
    state.key = null; state.iv = null; state.chunks = []; state.aad = []; if (state.decrypt) state.tag = null;
    const raw = backend(JSON.stringify(payload)); if (typeof raw !== 'string' || raw.length > 400000) throw new Error('AES operation failed');
    let response; try { response = JSON.parse(raw); } catch (_) { throw new Error('AES operation failed'); }
    if (response.error === 'authentication') throw new Error('Unsupported state or unable to authenticate data');
    if (response.error === 'alignment') throw cryptoFailure(Error, 'ERR_OSSL_WRONG_FINAL_BLOCK_LENGTH', 'Wrong final block length');
    if (response.error === 'padding') throw cryptoFailure(Error, 'ERR_OSSL_BAD_DECRYPT', 'Bad decrypt');
    if (response.error === 'limit') throw new RangeError('Cipher output limit exceeded');
    const output = cipherDecode(response.data);
    if (state.mode === 'gcm' && !state.decrypt) { const tag = cipherDecode(response.tag); if (tag.length !== 16) throw new Error('Invalid cipher response'); state.tag = tag; }
    return outputEncoding ? output.toString(outputEncoding) : output;
  }
}
export function createCipheriv(algorithm, key, iv, options) { return new BufferedCipher(algorithm, key, iv, options, false); }
export function createDecipheriv(algorithm, key, iv, options) { return new BufferedCipher(algorithm, key, iv, options, true); }

const viewPrototype = Object.getPrototypeOf(Uint8Array.prototype);
const getByteWindow = prototype => ['buffer', 'byteOffset', 'byteLength'].map(
  field => Object.getOwnPropertyDescriptor(prototype, field).get
);
const typedLength = Object.getOwnPropertyDescriptor(viewPrototype, 'length').get;
const typedWindow = getByteWindow(viewPrototype);
const dataWindow = getByteWindow(DataView.prototype);
const arrayBufferLength = Object.getOwnPropertyDescriptor(ArrayBuffer.prototype, 'byteLength').get;
function compareError(message, code, Kind) {
  const error = new Kind(message);
  error.code = code;
  return error;
}
function comparisonView(value) {
  if (ArrayBuffer.isView(value)) {
    let fields;
    try { fields = typedWindow.map(field => field.call(value)); }
    catch (_) { fields = dataWindow.map(field => field.call(value)); }
    arrayBufferLength.call(fields[0]);
    return new Uint8Array(...fields);
  }
  try { arrayBufferLength.call(value); return new Uint8Array(value); }
  catch (_) { throw compareError('Expected byte array or ArrayBuffer', 'ERR_INVALID_ARG_TYPE', TypeError); }
}
const comparisonLimit = 256 * 1024;
const leadByte = [0, 0, 0xc0, 0xe0, 0xf0];
function checkComparisonSize(size, limit = comparisonLimit) {
  if (!Number.isSafeInteger(size) || size < 0 || size > limit)
    throw compareError('Comparison exceeds byte limit', 'ERR_OUT_OF_RANGE', RangeError);
}
function comparisonBytes(value) {
  if (typeof value === 'string') {
    checkComparisonSize(value.length);
    // Preserve isolated surrogate code units instead of folding them into U+FFFD.
    const bytes = new Uint8Array(Math.min(value.length * 3, comparisonLimit));
    let end = 0;
    for (const character of value) {
      const point = character.codePointAt(0);
      const width = point <= 127 ? 1 : point <= 2047 ? 2 : point <= 65535 ? 3 : 4;
      end += width;
      checkComparisonSize(end);
      let rest = point;
      for (let i = 1; i < width; ++i) {
        bytes[end - i] = 128 | (rest & 63);
        rest >>>= 6;
      }
      bytes[end - width] = leadByte[width] | rest;
    }
    return bytes.subarray(0, end);
  }
  if (ArrayBuffer.isView(value) || value instanceof ArrayBuffer) {
    if (tinycastCrypto && ArrayBuffer.isView(value) && !(value instanceof Uint8Array))
      throw new TypeError('Unsupported comparison view');
    const view = comparisonView(value);
    checkComparisonSize(view.length);
    // Snapshot the selected bytes before evaluating getters on the other argument.
    return new Uint8Array(view);
  }
  const items = Array.isArray(value) ? value :
    value && typeof value === 'object' && value.type === 'Buffer' ? value.data : null;
  if (!Array.isArray(items))
    throw compareError('Unsupported comparison input', 'ERR_INVALID_ARG_TYPE', TypeError);
  return iterableBytes(items, comparisonLimit);
}
function iterableBytes(items, limit) {
  const count = items.length;
  checkComparisonSize(count, limit);
  const iterator = items[Symbol.iterator];
  if (iterator != null) {
    // Typed-array construction collects iterable values before numeric conversion.
    // Check the yield count independently of the array's declared length.
    const values = [];
    for (const item of { [Symbol.iterator]() { return Reflect.apply(iterator, items, []); } }) {
      checkComparisonSize(values.length + 1, limit);
      values.push(item);
    }
    const bytes = new Uint8Array(values.length);
    for (let i = 0; i < values.length; ++i) bytes[i] = values[i];
    return bytes;
  }
  const bytes = new Uint8Array(count);
  for (let i = 0; i < count; ++i) bytes[i] = items[i];
  return bytes;
}
export function timingSafeEqual(left, right) {
  const a = comparisonBytes(left), b = comparisonBytes(right);
  if (a.length !== b.length) return false;
  const equal = globalThis.keylane?.timingSafeEqualBytes;
  if (typeof equal !== 'function') throw new Error('Secure comparison unavailable');
  const result = equal(a, b);
  if (result !== 0 && result !== 1) throw new Error('Secure comparison failed');
  return result === 1;
}
export default Object.freeze({ randomUUID, randomBytes, randomFillSync, randomInt, timingSafeEqual, pbkdf2Sync, pbkdf2, createCipheriv, createDecipheriv, createHash, createHmac, getHashes });
"""#
}

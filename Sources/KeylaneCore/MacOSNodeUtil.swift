import Foundation

/// Pure utility operations; no execution or filesystem bridge.
enum MacOSNodeUtil {
    static let file = MacOSExtensionBuild.File(path: "node_modules/@keylane/node-util/index.js", body: Data(source.utf8))
    static let typesFile = MacOSExtensionBuild.File(path: "node_modules/@keylane/node-util/types.cjs", body: Data("module.exports = require('./index.js').types;".utf8))
    static func files(for semantics: MacOSNodeSemantics) -> [MacOSExtensionBuild.File] {
        #if KEYLANE_LOCAL_STORE_TEST
        if semantics == .tinycast {
            return [.init(path: file.path, body: Data(trialSource.utf8)), typesFile,
                    .init(path: "node_modules/@keylane/node-util/standard.js", body: file.body)]
        }
        #endif
        return [file, typesFile]
    }

    private static let source = #"""
const custom = Symbol.for('nodejs.util.promisify.custom');
function invalid(message) { const error = new TypeError(message); error.code = 'ERR_INVALID_ARG_TYPE'; return error; }
export function promisify(original) {
  if (typeof original !== 'function') throw invalid('The original argument must be a function');
  const preferred = original[custom];
  if (preferred) {
    if (typeof preferred !== 'function') throw invalid('The custom promisified value must be a function');
    Object.defineProperty(preferred, custom, { value: preferred, enumerable: false, writable: false, configurable: true });
    return preferred;
  }
  function wrapped(...args) {
    return new Promise((resolve, reject) => {
      original.apply(this, [...args, (error, value) => error ? reject(error) : resolve(value)]);
    });
  }
  Object.setPrototypeOf(wrapped, Object.getPrototypeOf(original));
  Object.defineProperty(wrapped, custom, { value: wrapped, enumerable: false, writable: false, configurable: true });
  const properties = Object.getOwnPropertyDescriptors(original);
  delete properties.length;
  Object.defineProperties(wrapped, properties);
  return wrapped;
}
promisify.custom = custom;
// Bounded deep comparison. Unsupported object families fail explicitly.
export function isDeepStrictEqual(left, right) {
  const activeLeft = new WeakMap(), activeRight = new WeakMap();
  let work = 0, depth = 0, byteWork = 0;
  const limit = 20000, maxItems = 1024, maxBytes = 65536, byteLimit = 1024 * 1024;
  const sizeGetter = proto => Object.getOwnPropertyDescriptor(proto, 'size').get;
  const bufferGetter = Object.getOwnPropertyDescriptor(ArrayBuffer.prototype, 'byteLength').get;
  const typedProto = Object.getPrototypeOf(Uint8Array.prototype);
  const slot = (proto, name, value) => Object.getOwnPropertyDescriptor(proto, name).get.call(value);
  function spend(n = 1) { work += n; if (work > limit) throw new RangeError('Deep comparison work limit exceeded'); }
  function keys(object, indexed) {
    const names = Object.keys(object).filter(key => !indexed || !/^(0|[1-9][0-9]*)$/.test(key));
    const symbols = Object.getOwnPropertySymbols(object).filter(key => Object.prototype.propertyIsEnumerable.call(object, key));
    if (names.length + symbols.length > maxItems) throw new RangeError('Deep comparison property limit exceeded');
    return names.concat(symbols);
  }
  function properties(a, b, indexed = false) {
    const x = keys(a, indexed), y = keys(b, indexed);
    if (x.length !== y.length) return false;
    for (const key of x) {
      spend();
      if (!Object.prototype.propertyIsEnumerable.call(b, key) || !compare(a[key], b[key])) return false;
    }
    return true;
  }
  function unordered(a, b, pairs) {
    const nativeSize = sizeGetter(pairs ? Map.prototype : Set.prototype);
    const size = nativeSize.call(a);
    if (size !== nativeSize.call(b)) return false;
    if (size > maxItems) throw new RangeError('Deep comparison collection limit exceeded');
    const entries = pairs ? Map.prototype.entries : Set.prototype.values;
    const candidates = Array.from(entries.call(b)), used = new Set();
    outer: for (const value of entries.call(a)) {
      for (let i = 0; i < candidates.length; i++) {
        if (used.has(i)) continue;
        spend();
        const candidate = candidates[i];
        if (pairs ? compare(value[0], candidate[0]) && compare(value[1], candidate[1]) : compare(value, candidate)) {
          used.add(i); continue outer;
        }
      }
      return false;
    }
    return true;
  }
  function byteView(value) {
    if (value instanceof ArrayBuffer) {
      const length = bufferGetter.call(value);
      if (length > maxBytes) throw new RangeError('Deep comparison byte limit exceeded');
      return new Uint8Array(value, 0, length);
    }
    const proto = value instanceof DataView ? DataView.prototype : typedProto;
    const buffer = slot(proto, 'buffer', value), offset = slot(proto, 'byteOffset', value);
    const length = slot(proto, 'byteLength', value);
    if (length > maxBytes) throw new RangeError('Deep comparison byte limit exceeded');
    return new Uint8Array(buffer, offset, length);
  }
  function bytes(a, b) {
    const x = byteView(a), y = byteView(b);
    if (x.length !== y.length) return false;
    byteWork += x.length;
    if (byteWork > byteLimit) throw new RangeError('Deep comparison byte work limit exceeded');
    for (let i = 0; i < x.length; i++) if (x[i] !== y[i]) return false;
    return true;
  }
  function compare(a, b) {
    spend();
    if (Object.is(a, b)) return true;
    if (a === null || b === null || typeof a !== 'object' || typeof b !== 'object') return false;
    if (Array.isArray(a) !== Array.isArray(b)) return false;
    const proto = Object.getPrototypeOf(a);
    if (proto !== Object.getPrototypeOf(b)) return false;
    if (activeLeft.has(a) || activeRight.has(b)) return activeLeft.get(a) === b && activeRight.get(b) === a;
    if (depth >= 128) throw new RangeError('Deep comparison depth limit exceeded');
    depth++; activeLeft.set(a, b); activeRight.set(b, a);
    try {
      if (Array.isArray(a)) return a.length === b.length && properties(a, b);
      if (proto === Object.prototype || proto === null) return properties(a, b);
      if (proto === Date.prototype) return Object.is(Date.prototype.getTime.call(a), Date.prototype.getTime.call(b)) && properties(a, b);
      if (proto === Map.prototype) return unordered(a, b, true) && properties(a, b);
      if (proto === Set.prototype) return unordered(a, b, false) && properties(a, b);
      if (proto === ArrayBuffer.prototype) return bytes(a, b) && properties(a, b);
      if (ArrayBuffer.isView(a) && ArrayBuffer.isView(b)) return bytes(a, b) && properties(a, b, !(a instanceof DataView));
      throw new TypeError('isDeepStrictEqual does not support this object type');
    } finally { activeLeft.delete(a); activeRight.delete(b); depth--; }
  }
  return compare(left, right);
}
// Matching uses only the virtual guest environment. Limits bound guest-supplied work.
function debugMatch(pattern, section) {
  const p = pattern.toLowerCase(), s = section.toLowerCase();
  let i = 0, j = 0, star = -1, restart = 0;
  while (j < s.length) {
    if (i < p.length && p[i] === '*') { star = i++; restart = j; }
    else if (i < p.length && p[i] === s[j]) { i++; j++; }
    else if (star >= 0) { i = star + 1; j = ++restart; }
    else return false;
  }
  while (p[i] === '*') i++;
  return i === p.length;
}
export function debuglog(section, onLogger) {
  const name = String(section), value = String(globalThis.process?.env?.NODE_DEBUG || '');
  if (name.length > 256 || value.length > 4096) throw new RangeError('Debug selector limit exceeded');
  const tokens = value.split(/[\s,]+/).filter(Boolean);
  if (tokens.length > 128 || tokens.some(token => token.length > 256)) throw new RangeError('Debug selector limit exceeded');
  const enabled = tokens.some(token => debugMatch(token, name));
  const logger = enabled ? (...args) => {
    const guest = globalThis.process;
    guest.stderr.write(name.toUpperCase() + ' ' + guest.pid + ': ' + format(...args) + '\n');
  } : () => {};
  logger.enabled = enabled;
  if (onLogger != null) onLogger(logger);
  return logger;
}
export const debug = debuglog;
export function callbackify(operation) {
  return function (...parameters) {
    const done = parameters[parameters.length - 1];
    const operands = parameters.slice(0, -1);
    const outcome = Reflect.apply(operation, undefined, operands);
    const deliver = value => Reflect.apply(done, undefined, [null, value]);
    Reflect.apply(outcome.then, outcome, [deliver, done]);
  };
}
export function inherits(constructor, ancestor) {
  if (constructor == null || !Object(constructor).prototype) return;
  if (ancestor == null || !Object(ancestor).prototype) return;
  const destination = Object(constructor).prototype;
  const inherited = Object(ancestor).prototype;
  Object.setPrototypeOf(destination, inherited);
  Reflect.set(constructor, 'super_', ancestor);
}
export function aborted(signal) {
  return new Promise(fulfill => {
    const notify = () => fulfill();
    if (signal.aborted) notify();
    else Reflect.apply(signal.addEventListener, signal, ['abort', notify, { once: true }]);
  });
}
// A bounded version of the frozen reference's formatting subset.
const formatLimit = 65536, formatItems = 1024;
function formatBudget() { return { used: 0, items: 0 }; }
function formatText(text, budget) { text = String(text); budget.used += text.length; if (budget.used > formatLimit) throw new RangeError('Format output limit exceeded'); return text; }
function inspectValue(value, depth, budget) {
  if (++budget.items > formatItems) throw new RangeError('Format item limit exceeded');
  if (typeof value === 'string') return formatText("'" + value + "'", budget);
  if (typeof value === 'function') return formatText('[Function: ' + (value.name || 'anonymous') + ']', budget);
  if (value instanceof Error) return formatText(value.stack || String(value), budget);
  if (value === null || typeof value !== 'object') return formatText(String(value), budget);
  if (depth < 0) return formatText(Array.isArray(value) ? '[Array]' : '[Object]', budget);
  if (Array.isArray(value)) {
    if (value.length > formatItems) throw new RangeError('Format item limit exceeded');
    const parts = value.map(item => inspectValue(item, depth - 1, budget));
    formatText('    '.slice(0, 4) + ', '.repeat(Math.max(0, parts.length - 1)), budget);
    return '[ ' + parts.join(', ') + ' ]';
  }
  const keys = Object.keys(value); if (keys.length > formatItems) throw new RangeError('Format item limit exceeded');
  const parts = keys.map(key => formatText(key + ': ', budget) + inspectValue(value[key], depth - 1, budget));
  formatText('    '.slice(0, 4) + ', '.repeat(Math.max(0, parts.length - 1)), budget);
  return '{ ' + parts.join(', ') + ' }';
}
export function inspect(value, depth = 2) { return inspectValue(value, depth, formatBudget()); }
inspect.custom = Symbol.for('nodejs.util.inspect.custom');
function stringifyFormat(value) {
  let count = 0, size = 0;
  const result = JSON.stringify(value, (key, item) => {
    if (++count > formatItems || (size += key.length + (typeof item === 'string' ? item.length : 0)) > formatLimit) throw new RangeError('Format JSON limit exceeded');
    return item;
  });
  if (typeof result === 'string' && result.length > formatLimit) throw new RangeError('Format JSON limit exceeded');
  return result;
}
export function format(first, ...rest) {
  if (rest.length > formatItems) throw new RangeError('Format item limit exceeded');
  const budget = formatBudget();
  if (typeof first !== 'string') { const result = [first, ...rest].map(value => inspectValue(value, 2, budget)).join(' '); if (result.length > formatLimit) throw new RangeError('Format output limit exceeded'); return result; }
  if (first.length > formatLimit) throw new RangeError('Format output limit exceeded');
  let index = 0;
  const output = first.replace(/%[sdifjoO%]/g, token => {
    if (token === '%%') return '%';
    if (index >= rest.length) return token;
    const value = rest[index++];
    if (token === '%s') return typeof value === 'string' ? formatText(value, budget) : inspectValue(value, 2, budget);
    if (token === '%d' || token === '%i') return formatText(String(parseInt(value, 10)), budget);
    if (token === '%f') return formatText(String(parseFloat(value)), budget);
    if (token === '%j') return formatText(String(stringifyFormat(value)), budget);
    return inspectValue(value, 2, budget);
  });
  const result = [output, ...rest.slice(index).map(value => inspectValue(value, 2, budget))].join(' ');
  if (result.length > formatLimit) throw new RangeError('Format output limit exceeded');
  return result;
}
export function formatWithOptions(_options, ...args) { return format(...args); }

export function stripVTControlCharacters(value) {
  const input = String(value);
  let output = '';
  let oscTerminatorExhausted = false;
  const finalByte = c => 'ABCDEFGHIJKLMNOPRSTZcfghijklmnqrstuy=><~'.includes(c);
  for (let i = 0; i < input.length;) {
    const start = i, code = input.charCodeAt(i);
    if (code !== 0x1b && code !== 0x9b) { output += input[i++]; continue; }
    i++;
    let csi = code === 0x9b;
    if (!csi && input[i] === ']') {
      if (!oscTerminatorExhausted) {
        let end = i + 1;
        while (end < input.length && input.charCodeAt(end) !== 7 && !(input.charCodeAt(end) === 0x1b && input[end + 1] === '\\')) end++;
        if (end < input.length) { i = input.charCodeAt(end) === 7 ? end + 1 : end + 2; continue; }
        oscTerminatorExhausted = true;
      }
      csi = true; i++;
    }
    // BEL-terminated control payloads may use the same prefix set as CSI.
    // Scan only the candidate's valid payload, so malformed adjacent introducers
    // cannot trigger repeated scans over the remaining input.
    let payload = i;
    while (payload < input.length && '[()#;?'.includes(input[payload])) payload++;
    const alnum = c => (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9');
    const extra = c => alnum(c) || '-/#&.:=?%@~_'.includes(c);
    function terminated(pos) {
      let end = pos;
      while (end < input.length && alnum(input[end])) end++;
      while (input[end] === ';') { end++; while (end < input.length && extra(input[end])) end++; }
      return input.charCodeAt(end) === 7 ? end + 1 : -1;
    }
    let semicolon = i;
    while (semicolon < payload && input[semicolon] !== ';') semicolon++;
    const end = terminated(payload);
    if (end >= 0) { i = end; continue; }
    const alternateEnd = semicolon < payload ? terminated(semicolon) : -1;
    if (!csi && i < input.length && '[()#;?'.includes(input[i])) { csi = true; i++; }
    if (!csi && input.charCodeAt(i) >= 48 && input.charCodeAt(i) <= 57) csi = true;
    if (csi) {
      while (i < input.length && '?;()[]#'.includes(input[i])) i++;
      const digits = i; while (i < input.length && input.charCodeAt(i) >= 48 && input.charCodeAt(i) <= 57 && i - digits < 4) i++;
      while (input[i] === ';') {
        i++; const group = i; while (i < input.length && input.charCodeAt(i) >= 48 && input.charCodeAt(i) <= 57 && i - group < 4) i++;
      }
      if (i < input.length && (finalByte(input[i]) || (input[i] >= '0' && input[i] <= '9'))) { i++; continue; }
      let lastDigit = i - 1;
      while (lastDigit >= digits && (input[lastDigit] < '0' || input[lastDigit] > '9')) lastDigit--;
      if (lastDigit >= digits) { i = lastDigit + 1; continue; }
      if (alternateEnd >= 0) { i = alternateEnd; continue; }
      i = start + 1; output += input[start]; continue;
    }
    if (i < input.length && (finalByte(input[i]) || (input[i] >= '0' && input[i] <= '9'))) { i++; continue; }
    if (alternateEnd >= 0) { i = alternateEnd; continue; }
    output += input[start];
  }
  return output;
}
// Capture intrinsic operations once; supplied values are never queried for their properties.
const applyBrand = Reflect.apply;
const brandPrototype = Object.getPrototypeOf;
const generatorObjectPrototype = Object.getPrototypeOf((function* () {}).prototype);
// Match the reference's Promise-like convention without invoking then or attaching a reaction.
function isPromiseLike(value) {
  return value !== null && (typeof value === 'object' || typeof value === 'function')
    && typeof value.then === 'function';
}
function hasGeneratorPrototype(value) {
  if (typeof value !== 'object' || value === null) return false;
  try {
    for (let depth = 0; depth < 64 && value !== null; depth++) {
      value = brandPrototype(value);
      if (value === generatorObjectPrototype) return true;
    }
  } catch (_) {}
  return false;
}
const errorIsError = typeof Error.isError === 'function' ? Error.isError : undefined;
const getBrand = (object, key) => Object.getOwnPropertyDescriptor(object, key).get;
const isViewBrand = ArrayBuffer.isView;
const typedTag = getBrand(Object.getPrototypeOf(Uint8Array.prototype), Symbol.toStringTag);
const dateBrand = Date.prototype.getTime, regexBrand = getBrand(RegExp.prototype, 'source');
const mapBrand = Map.prototype.has, setBrand = Set.prototype.has;
const weakMapBrand = WeakMap.prototype.has, weakSetBrand = WeakSet.prototype.has;
const bufferBrand = getBrand(ArrayBuffer.prototype, 'byteLength');
const sharedBrand = typeof SharedArrayBuffer === 'undefined' || SharedArrayBuffer === ArrayBuffer
  ? undefined : getBrand(SharedArrayBuffer.prototype, 'byteLength');
const dataViewBrand = getBrand(DataView.prototype, 'buffer');
const checkBrand = (operation, value, args = []) => {
  if (!operation) return false;
  try { applyBrand(operation, value, args); return true; } catch (_) { return false; }
};
const typedName = value => { if (!isViewBrand(value)) return undefined; try { return applyBrand(typedTag, value, []); } catch (_) { return undefined; } };
const boxedOperations = { Boolean: Boolean.prototype.valueOf, Number: Number.prototype.valueOf,
  String: String.prototype.valueOf, Symbol: Symbol.prototype.valueOf, BigInt: BigInt.prototype.valueOf };
const boxedMethods = Object.values(boxedOperations);
const brandChecks = {
  isDate: v => checkBrand(dateBrand, v),
  isPromise: isPromiseLike,
  isGeneratorObject: hasGeneratorPrototype,
  isRegExp: v => checkBrand(regexBrand, v),
  isMap: v => checkBrand(mapBrand, v, [null]),
  isSet: v => checkBrand(setBrand, v, [null]),
  isWeakMap: v => checkBrand(weakMapBrand, v, [brandChecks]),
  isWeakSet: v => checkBrand(weakSetBrand, v, [brandChecks]),
  isArrayBuffer: v => checkBrand(bufferBrand, v),
  isSharedArrayBuffer: v => checkBrand(sharedBrand, v),
  isArrayBufferView: v => isViewBrand(v),
  isDataView: v => checkBrand(dataViewBrand, v),
  isTypedArray: v => typedName(v) !== undefined,
};
if (errorIsError) brandChecks.isNativeError = v => applyBrand(errorIsError, undefined, [v]);
brandChecks.isAnyArrayBuffer = v => brandChecks.isArrayBuffer(v) || brandChecks.isSharedArrayBuffer(v);
for (const name of ['Int8Array','Uint8Array','Uint8ClampedArray','Int16Array','Uint16Array','Int32Array','Uint32Array','Float32Array','Float64Array','BigInt64Array','BigUint64Array'])
  brandChecks['is' + name] = value => typedName(value) === name;
for (const [name, operation] of Object.entries(boxedOperations))
  brandChecks['is' + name + 'Object'] = value => typeof value === 'object' && value !== null && checkBrand(operation, value);
brandChecks.isBoxedPrimitive = value => {
  if (typeof value !== 'object' || value === null) return false;
  for (const operation of boxedMethods) if (checkBrand(operation, value)) return true;
  return false;
};
// In this realm the prototype chain tells us the function kind without
// parsing parameter lists, computed names or bodies. Check the intrinsic
// source prefix as well: bound functions and callable proxies can share the
// prototype but expose native source. This is not a security boundary.
const functionSource = Function.prototype.toString;
const objectTag = Object.prototype.toString;
const argumentTag = Symbol.toStringTag;
const asyncPrototype = brandPrototype(async () => {});
const generatorPrototype = brandPrototype(function* () {});
const asyncGeneratorPrototype = brandPrototype(async function* () {});
function matchesFunctionKind(value, expected) {
  if (typeof value !== 'function') return false;
  try {
    const source = applyBrand(functionSource, value, []).slice(0, 65536);
    const isAsync = source.startsWith('async');
    if (!isAsync && !source.startsWith('*')) {
      if (expected !== generatorPrototype || !source.startsWith('function')) return false;
      // Skip trivia one token at a time, without backtracking across comments.
      const trivia = /\s+|\/\*[^]*?\*\/|\/\/[^\r\n\u2028\u2029]*/y;
      let offset = 'function'.length;
      trivia.lastIndex = offset;
      while (trivia.test(source)) offset = trivia.lastIndex;
      if (source[offset] !== '*') return false;
    }
    // Subclasses may insert intermediate prototypes. Stop at the nearest
    // recognized kind and bound traversal even for cyclic proxy traps.
    for (let depth = 0; depth < 64 && value !== null; depth++) {
      value = brandPrototype(value);
      if (value === asyncGeneratorPrototype) return isAsync;
      if (value === asyncPrototype || value === generatorPrototype) {
        return isAsync === (expected === asyncPrototype) && value === expected;
      }
    }
    return false;
  } catch (_) { return false; }
}
brandChecks.isAsyncFunction = value => matchesFunctionKind(value, asyncPrototype);
brandChecks.isGeneratorFunction = value => matchesFunctionKind(value, generatorPrototype);
// A visible tag is never trusted; proxy traps may still imitate built-in tags.
brandChecks.isArgumentsObject = value => {
  if (value === null || (typeof value !== 'object' && typeof value !== 'function')) return false;
  try { return !(argumentTag in value) && applyBrand(objectTag, value, []) === '[object Arguments]'; }
  catch (_) { return false; }
};
// Match the runtime's Module tag convention, not a security or native-brand check.
brandChecks.isModuleNamespaceObject = value =>
  value != null && applyBrand(objectTag, value, []) === '[object Module]';
export const types = Object.freeze(brandChecks);
export default Object.freeze({ promisify, isDeepStrictEqual, callbackify, inherits, aborted, inspect, format, formatWithOptions, stripVTControlCharacters, debuglog, debug, types });
"""#

    #if KEYLANE_LOCAL_STORE_TEST
    private static let trialSource = #"""
import base from './standard.js';
export * from './standard.js';

// This profile uses the serialized representation, including property order
// and serialization failures. Node's strict assertion entry uses the base comparator.
export function isDeepStrictEqual(left, right) {
  const first = JSON.stringify(left);
  return first === JSON.stringify(right);
}

export function stripVTControlCharacters(value) {
  const input = String(value);
  // Match only at the end of a scanned control prefix. In particular an
  // unterminated title must not consume the rest of the printable line.
  const bell = /(?:[a-z0-9]+(?:;[a-z0-9_./#&:=?%@~-]*)*|(?:;[a-z0-9_./#&:=?%@~-]+)*)\x07/iy;
  const numeric = /(?:[0-9]{1,4}(?:;[0-9]{0,4})*)?[0-9A-PR-TZcf-nq-uy=><~]/y;
  let result = '', start = 0;
  for (let pos = 0; pos < input.length; pos++) {
    if (input.charCodeAt(pos) !== 27 && input.charCodeAt(pos) !== 155) continue;
    let cursor = pos + 1, alternate = -1;
    while (cursor < input.length && '[]()#;?'.includes(input[cursor])) {
      if (input[cursor] === ';') alternate = cursor;
      cursor++;
    }
    bell.lastIndex = numeric.lastIndex = cursor;
    let end;
    if (bell.test(input)) end = bell.lastIndex;
    else if (numeric.test(input)) end = numeric.lastIndex;
    else if (alternate >= 0) {
      bell.lastIndex = alternate;
      if (bell.test(input)) end = bell.lastIndex;
    }
    if (end === undefined) continue;
    result += input.slice(start, pos);
    start = end;
    pos = end - 1;
  }
  return result + input.slice(start);
}

const checks = { ...base.types };
// These four predicates have no native identity provider in the trial guest.
for (const name of ['isProxy', 'isExternal', 'isCryptoKey', 'isKeyObject']) checks[name] = () => false;
for (const Type of [Date, RegExp, Map, Set, WeakMap, WeakSet, ArrayBuffer, DataView,
                    Int8Array, Int16Array, Int32Array, Uint8Array, Uint8ClampedArray,
                    Uint16Array, Uint32Array, Float32Array, Float64Array, BigInt64Array, BigUint64Array]) {
  checks['is' + Type.name] = value => value instanceof Type;
}
const tag = value => Object.prototype.toString.call(value);
for (const [key, name] of Object.entries({
  ArgumentsObject: 'Arguments', ModuleNamespaceObject: 'Module', GeneratorObject: 'Generator',
  AsyncFunction: 'AsyncFunction', GeneratorFunction: 'GeneratorFunction', SharedArrayBuffer: 'SharedArrayBuffer'
})) {
  checks['is' + key] = value => tag(value) === '[object ' + name + ']';
}
const boxes = ['Number', 'Boolean', 'Symbol', 'String', 'BigInt'];
for (const name of boxes) {
  checks['is' + name + 'Object'] = value => value !== null && typeof value === 'object' && tag(value) === '[object ' + name + ']';
}
const boxedTags = new Set(boxes.map(name => '[object ' + name + ']'));
checks.isBoxedPrimitive = value => value !== null && typeof value === 'object' && boxedTags.has(tag(value));
checks.isNativeError = value => value instanceof Error;
checks.isPromise = value => Boolean(value) && typeof value.then === 'function';
checks.isAnyArrayBuffer = value => checks.isArrayBuffer(value) || checks.isSharedArrayBuffer(value);
checks.isArrayBufferView = value => ArrayBuffer.isView(value);
checks.isTypedArray = value => checks.isArrayBufferView(value) && !checks.isDataView(value);
export const types = Object.freeze(checks);
export default Object.freeze({ ...base, types, isDeepStrictEqual, stripVTControlCharacters });
"""#
    #endif
}

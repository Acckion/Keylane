import Foundation

/// Pure query-string conversion; no filesystem, process, or network access.
enum MacOSNodeQueryString {
    static let root = "node_modules/@keylane/node-querystring"
    static let file = MacOSExtensionBuild.File(path: root + "/index.js", body: Data(source.utf8))
    private static let source = #"""
const hex = n => n >= 48 && n <= 57 ? n - 48 : n >= 65 && n <= 70 ? n - 55 : n >= 97 && n <= 102 ? n - 87 : -1;
function decodeBytes(bytes) {
  let result = '';
  for (let i = 0; i < bytes.length;) {
    const first = bytes[i++];
    if (first < 128) { result += String.fromCharCode(first); continue; }
    const count = first >= 0xc2 && first <= 0xdf ? 1 : first >= 0xe0 && first <= 0xef ? 2 : first >= 0xf0 && first <= 0xf4 ? 3 : 0;
    if (!count) { result += '\ufffd'; continue; }
    let cp = first & (0x7f >> count), used = 0;
    while (used < count && i < bytes.length) {
      const b = bytes[i];
      if ((b & 0xc0) !== 0x80 || (used === 0 && ((first === 0xe0 && b < 0xa0) || (first === 0xed && b >= 0xa0) || (first === 0xf0 && b < 0x90) || (first === 0xf4 && b >= 0x90)))) break;
      cp = (cp << 6) | (b & 0x3f); i++; used++;
    }
    result += used === count ? String.fromCodePoint(cp) : '\ufffd';
  }
  return result;
}
export function escape(value) { return encodeURIComponent(value); }
export function unescape(value, decodeSpaces = false) {
  const text = `${value}`;
  try { return decodeURIComponent(text); } catch (_) {}
  const bytes = [];
  for (let i = 0; i < text.length; i++) {
    if (text[i] === '%' && i + 2 < text.length) {
      const a = hex(text.charCodeAt(i + 1)), b = hex(text.charCodeAt(i + 2));
      if (a >= 0 && b >= 0) { bytes.push((a << 4) | b); i += 2; continue; }
    }
    bytes.push(decodeSpaces && text[i] === '+' ? 32 : text.charCodeAt(i) & 255);
  }
  return decodeBytes(bytes);
}
export function parse(text, separator = '&', equals = '=', options = undefined) {
  const result = Object.create(null);
  if (typeof text !== 'string' || text.length === 0) return result;
  separator = String(separator || '&') || '&';
  equals = String(equals || '=') || '=';
  const custom = typeof options?.decodeURIComponent === 'function' ? options.decodeURIComponent : null;
  const decode = (v, isKey) => {
    if (!v.length) return '';
    if (!custom) {
      if (!v.includes('%')) return v.replace(/\+/g, ' ');
      // Partial delimiter matches do not participate in escape detection.
      let pending = 0, sepIndex = 0, eqIndex = 0;
      for (let i = 0; i < v.length; i++) {
        const ch = v[i];
        if (separator.length > 1 && ch === separator[sepIndex]) { sepIndex++; continue; }
        sepIndex = 0;
        if (isKey && equals.length > 1 && ch === equals[eqIndex]) { eqIndex++; continue; }
        eqIndex = 0;
        if (!isKey && ch === '+') continue;
        if (ch === '%') pending = 2;
        else if (pending && hex(v.charCodeAt(i)) >= 0) {
          if (--pending === 0) return unescape(v.replace(/\+/g, ' '));
        } else pending = 0;
      }
      return v.replace(/\+/g, ' ');
    }
    const x = v.replace(/\+/g, '%20');
    try { return custom(x); } catch (_) { return unescape(x); }
  };
  const max = typeof options?.maxKeys === 'number' ? Math.trunc(options.maxKeys) : 1000;
  // Keep the existing joint multi-character case. Otherwise a failed prefix consumes that prefix, without retrying its suffix.
  function delimiter(input, token, start) {
    if (token.length === 1 || (separator.length > 1 && equals.length > 1)) return input.indexOf(token, start);
    let matched = 0;
    for (let i = start; i < input.length; i++) {
      if (input[i] !== token[matched]) { matched = 0; continue; }
      if (++matched === token.length) return i + 1 - matched;
    }
    return -1;
  }
  let count = 0;
  let offset = 0;
  while (offset <= text.length && !(max > 0 && count >= max)) {
    const next = delimiter(text, separator, offset);
    const end = next < 0 ? text.length : next;
    const pair = text.slice(offset, end);
    count++;
    if (pair) {
      const at = delimiter(pair, equals, 0);
      const rawKey = at < 0 ? pair : pair.slice(0, at);
      const key = decode(rawKey, true);
      const value = decode(at < 0 ? '' : pair.slice(at + equals.length), false);
      if (!Object.prototype.hasOwnProperty.call(result, key)) result[key] = value;
      else if (Array.isArray(result[key])) result[key].push(value);
      else result[key] = [result[key], value];
    }
    if (next < 0) break;
    offset = next + separator.length;
  }
  return result;
}
function primitive(value) {
  if (typeof value === 'string') return value;
  if (typeof value === 'number') return Number.isFinite(value) ? String(value) : '';
  if (typeof value === 'boolean' || typeof value === 'bigint') return String(value);
  return '';
}
export function stringify(object, separator = '&', equals = '=', options = undefined) {
  if (object === null || typeof object !== 'object') return '';
  separator = separator || '&';
  equals = equals || '=';
  const encode = typeof options?.encodeURIComponent === 'function' ? options.encodeURIComponent : escape;
  const output = [];
  for (const key of Object.keys(object)) {
    const entry = object[key];
    const prefix = encode(key) + equals;
    const values = Array.isArray(entry) ? entry : [entry];
    // The encoder may change the array while serializing it.
    const length = values.length;
    for (let i = 0; i < length; i++) output.push(prefix + encode(primitive(values[i])));
  }
  return output.join(separator);
}
export default Object.freeze({ parse, stringify, escape, unescape });
"""#
}

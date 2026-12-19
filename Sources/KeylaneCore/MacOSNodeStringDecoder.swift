import Foundation

/// Pure byte-to-string projection; the UTF-8 decoder is already used privately by the URL shim.
enum MacOSNodeStringDecoder {
    static let root = "node_modules/@keylane/node-string-decoder"
    static let file = MacOSExtensionBuild.File(path: root + "/index.js", body: Data(source.utf8))
    private static let source = #"""
import UTF8Decoder from '@keylane/node-url/utf8.cjs';
function toBytes(value) {
  if (typeof value === 'string') return new TextEncoder().encode(value);
  if (value instanceof ArrayBuffer) return new Uint8Array(value);
  if (value instanceof Uint8Array) return new Uint8Array(value);
  if (Array.isArray(value)) return Uint8Array.from(value);
  if (value && typeof value === 'object' && value.type === 'Buffer' && Array.isArray(value.data)) return Uint8Array.from(value.data);
  throw new TypeError('Expected bytes');
}
function base64(bytes, url) {
  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  let result = '';
  for (let i = 0; i < bytes.length; i += 3) {
    const left = bytes.length - i, bits = (bytes[i] << 16) | ((bytes[i+1] || 0) << 8) | (bytes[i+2] || 0);
    result += alphabet[(bits >>> 18) & 63] + alphabet[(bits >>> 12) & 63] + (left > 1 ? alphabet[(bits >>> 6) & 63] : '=') + (left > 2 ? alphabet[bits & 63] : '=');
  }
  return url ? result.replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '') : result;
}
export class StringDecoder {
  constructor(encoding = 'utf8') { this.encoding = encoding; }
  write(value) {
    const bytes = toBytes(value), name = String(this.encoding || 'utf8').toLowerCase();
    if (name === 'base64' || name === 'base64url') return base64(bytes, name === 'base64url');
    if (name === 'hex') return Array.from(bytes, x => x.toString(16).padStart(2, '0')).join('');
    if (name === 'latin1' || name === 'binary' || name === 'ascii') return Array.from(bytes, x => String.fromCharCode(x)).join('');
    if (name === 'utf16le' || name === 'utf-16le' || name === 'ucs2' || name === 'ucs-2') {
      let out = ''; for (let i = 0; i + 1 < bytes.length; i += 2) out += String.fromCharCode(bytes[i] | (bytes[i+1] << 8));
      return out;
    }
    return new UTF8Decoder().decode(bytes);
  }
  end(value) { return value ? this.write(value) : ''; }
}
export default Object.freeze({ StringDecoder });
"""#
}

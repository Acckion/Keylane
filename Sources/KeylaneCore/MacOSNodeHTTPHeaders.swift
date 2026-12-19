import Foundation

/// Pure HTTP token validation; this module does not provide network access.
enum MacOSNodeHTTPHeaders {
    static let root = "node_modules/@keylane/node-http-headers"
    static let file = MacOSExtensionBuild.File(path: root + "/index.js", body: Data(source.utf8))
    private static let source = #"""
const maxInput = 256 * 1024;
function error(message, code) { const result = new TypeError(message); result.code = code; return result; }
const tokenMarks = new Set(Array.from("!#$%&'*+-.^_`|~"));
function isToken(name) {
  if (typeof name !== 'string' || name.length === 0) return false;
  if (name.length > maxInput) throw new RangeError('Header input limit exceeded');
  for (let index = 0; index < name.length; index++) {
    const unit = name.charCodeAt(index);
    if ((unit >= 48 && unit <= 57) || (unit >= 65 && unit <= 90) || (unit >= 97 && unit <= 122) || tokenMarks.has(name[index])) continue;
    return false;
  }
  return true;
}
export function validateHeaderName(name) {
  if (!isToken(name)) throw error(`Header name must be a valid HTTP token ["${name}"]`, 'ERR_INVALID_HTTP_TOKEN');
}
export function validateHeaderValue(name, value) {
  if (value === undefined) throw error(`Invalid value "undefined" for header "${name}"`, 'ERR_HTTP_INVALID_HEADER_VALUE');
  const input = String(value);
  if (input.length > maxInput) throw new RangeError('Header input limit exceeded');
  for (let index = 0; index < input.length; index++) {
    const unit = input.charCodeAt(index);
    if (unit === 9 || (unit >= 32 && unit <= 255 && unit !== 127)) continue;
    throw error(`Invalid character in header content ["${name}"]`, 'ERR_INVALID_CHAR');
  }
}
export default Object.freeze({ validateHeaderName, validateHeaderValue });
"""#
}

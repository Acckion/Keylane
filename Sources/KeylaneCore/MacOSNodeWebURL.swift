import Foundation

/// Fixed verified public dependencies, staged only for the reviewed macOS runtime.
enum MacOSNodeWebURL {
    static let root = "node_modules/@keylane/node-url"
    private static func node(_ name: String, _ version: String, _ digest: String,
                             edges: [RaycastStoreDependencyPlan.Edge] = []) -> RaycastStoreDependencyPlan.Node {
        .init(path: root + "/node_modules/" + name, name: name, version: version, dev: false,
              optional: false, devOptional: false, os: nil, cpu: nil, hasNativeBuild: false, edges: edges, blockers: [],
              registryTarball: URL(string: "https://registry.npmjs.org/\(name)/-/\(name)-\(version).tgz"),
              integrity: "sha512-" + digest)
    }
    private static func edge(_ name: String, _ version: String) -> RaycastStoreDependencyPlan.Edge {
        .init(name: name, requestedVersion: version, kind: .production,
              targetPath: root + "/node_modules/" + name, optionalPeer: false)
    }
    static let dependencies: [RaycastStoreDependencyPlan.Node] = [
        node("whatwg-url", "14.2.0", "De72GdQZzNTUBBChsXueQUnPKDkg/5A5zp7pFDuQAj5UFoENpiACU0wlCvzpAGnTkj++ihpKwKyYewn/XNUbKw==", edges: [edge("tr46", "^5.1.0"), edge("webidl-conversions", "^7.0.0")]),
        node("tr46", "5.1.1", "hdF5ZgjTqgAntKkklYw0R03MG2x/bSzTtkxmIRw/sTNV8YXsCJ1tfLAX23lhxhHJlEf3CRCOCGGWw3vI3GaSPw==", edges: [edge("punycode", "^2.3.1")]),
        node("punycode", "2.3.1", "vYt7UD1U9Wg6138shLtLOvdAu+8DsC/ilFtEVHcH+wydcSpNE20AfSOduf6MkRFahL5FY7X1oU7nKVZFtfq8Fg=="),
        node("webidl-conversions", "7.0.0", "VwddBukDzu71offAQR975unBIGqfKZpM+8ZX6ySk8nYhVoo5CYaZyzt3YBvYtRtO+aoGlqxPg/B87NGVZ/fu6g==")
    ]
    static let files: [MacOSExtensionBuild.File] = [
        MacOSNodeLegacyURL.file,
        .init(path: root + "/index.js", body: Data(api.utf8)),
        .init(path: root + "/core.cjs", body: Data(core.utf8)),
        .init(path: root + "/utf8.cjs", body: Data(utf8.utf8)),
        .init(path: root + "/globals.js", body: Data(globals.utf8)),
        .init(path: root + "/LICENSE-UNICODE.txt", body: Data(unicodeLicense.utf8))
    ]
    static func files(retainingLicenses licenses: [Data]) throws -> [MacOSExtensionBuild.File] {
        guard licenses.count == dependencies.count else { throw RaycastStoreDependencyArchive.Failure.integrity }
        let notices = try licenses.map { bytes -> String in
            guard bytes.count <= 32_768, let value = String(data: bytes, encoding: .utf8), !value.contains("*/") else {
                throw RaycastStoreDependencyArchive.Failure.integrity
            }
            return value
        } + [unicodeLicense]
        let header = Data(("/*!\n" + notices.joined(separator: "\n\n") + "\n*/\n").utf8)
        return files.map { file in
            file.path == root + "/core.cjs" ? .init(path: file.path, body: header + file.body) : file
        }
    }
    private static let unicodeLicense = #"""
UNICODE LICENSE V3

COPYRIGHT AND PERMISSION NOTICE

Copyright © 1991-2026 Unicode, Inc.

NOTICE TO USER: Carefully read the following legal agreement. BY
DOWNLOADING, INSTALLING, COPYING OR OTHERWISE USING DATA FILES, AND/OR
SOFTWARE, YOU UNEQUIVOCALLY ACCEPT, AND AGREE TO BE BOUND BY, ALL OF THE
TERMS AND CONDITIONS OF THIS AGREEMENT. IF YOU DO NOT AGREE, DO NOT
DOWNLOAD, INSTALL, COPY, DISTRIBUTE OR USE THE DATA FILES OR SOFTWARE.

Permission is hereby granted, free of charge, to any person obtaining a
copy of data files and any associated documentation (the "Data Files") or
software and any associated documentation (the "Software") to deal in the
Data Files or Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, and/or sell
copies of the Data Files or Software, and to permit persons to whom the
Data Files or Software are furnished to do so, provided that either (a)
this copyright and permission notice appear with all copies of the Data
Files or Software, or (b) this copyright and permission notice appear in
associated Documentation.

THE DATA FILES AND SOFTWARE ARE PROVIDED "AS IS", WITHOUT WARRANTY OF ANY
KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF
THIRD PARTY RIGHTS.

IN NO EVENT SHALL THE COPYRIGHT HOLDER OR HOLDERS INCLUDED IN THIS NOTICE
BE LIABLE FOR ANY CLAIM, OR ANY SPECIAL INDIRECT OR CONSEQUENTIAL DAMAGES,
OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS,
WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION,
ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THE DATA
FILES OR SOFTWARE.

Except as contained in this notice, the name of a copyright holder shall
not be used in advertising or otherwise to promote the sale, use or other
dealings in these Data Files or Software without prior written
authorization of the copyright holder.
"""#
    private static let api = #"""
import core from './core.cjs';
import path from '@keylane/node-path/index.js';
import { parse, format, resolve } from './legacy.js';
export { parse, format, resolve };
export const { URL, URLSearchParams } = core;
function fail(code, message, type = TypeError) { const error = new type(message); error.code = code; throw error; }
export function fileURLToPath(input, options) {
  if (options !== undefined && (options === null || typeof options !== 'object')) fail('ERR_INVALID_ARG_TYPE', 'options must be an object');
  if (options && options.windows === true) fail('ERR_INVALID_ARG_VALUE', 'Windows file URLs are not supported');
  let url;
  if (typeof input === 'string') url = new URL(input);
  else if (input instanceof URL) url = input;
  else fail('ERR_INVALID_ARG_TYPE', 'A URL or string is required');
  if (url.protocol !== 'file:') fail('ERR_INVALID_URL_SCHEME', 'URL must use file scheme');
  if (url.hostname) fail('ERR_INVALID_FILE_URL_HOST', 'File URL host must be localhost or empty');
  if (/%2f/i.test(url.pathname)) fail('ERR_INVALID_FILE_URL_PATH', 'Encoded slash is forbidden');
  return decodeURIComponent(url.pathname);
}
export function pathToFileURL(input, options) {
  if (typeof input !== 'string') fail('ERR_INVALID_ARG_TYPE', 'A path string is required');
  if (options !== undefined && (options === null || typeof options !== 'object')) fail('ERR_INVALID_ARG_TYPE', 'options must be an object');
  if (options && options.windows === true) fail('ERR_INVALID_ARG_VALUE', 'Windows file URLs are not supported');
  const trailing = input.endsWith('/');
  let pathname = path.resolve(input);
  if (trailing && !pathname.endsWith('/')) pathname += '/';
  let safe = '';
  for (const char of pathname) {
    const cp = char.codePointAt(0);
    safe += cp >= 0xd800 && cp <= 0xdfff ? '\ufffd' : char;
  }
  return new URL('file://' + encodeURI(safe).replace(/[?#]/g, char => '%' + char.charCodeAt(0).toString(16).toUpperCase()));
}
export default Object.freeze({ URL, URLSearchParams, fileURLToPath, pathToFileURL, parse, format, resolve });
"""#
    private static let core = #"""
const PrivateDecoder = require('./utf8.cjs');
const descriptor = Object.getOwnPropertyDescriptor(globalThis, 'TextDecoder');
const installDecoder = typeof globalThis.TextDecoder === 'undefined';
let web;
try {
  if (installDecoder) Object.defineProperty(globalThis, 'TextDecoder', { value: PrivateDecoder, configurable: true, writable: true });
  web = require('whatwg-url');
} finally {
  if (installDecoder) {
    if (descriptor) Object.defineProperty(globalThis, 'TextDecoder', descriptor);
    else delete globalThis.TextDecoder;
  }
}
module.exports = { URL: web.URL, URLSearchParams: web.URLSearchParams };
"""#
    private static let utf8 = #"""
// Private WHATWG URL dependency: UTF-8 decoder with ignoreBOM=true only.
class URLUTF8Decoder {
  decode(input) {
    const b = new Uint8Array(input.buffer, input.byteOffset, input.byteLength);
    let result = '', value = 0, need = 0, seen = 0, low = 0x80, high = 0xbf;
    for (let i = 0; i < b.length; i++) {
      const c = b[i];
      if (!need) {
        if (c < 0x80) { result += String.fromCodePoint(c); continue; }
        if (c >= 0xc2 && c <= 0xdf) { need = 1; value = c & 0x1f; }
        else if (c >= 0xe0 && c <= 0xef) { need = 2; value = c & 0x0f; if (c === 0xe0) low = 0xa0; if (c === 0xed) high = 0x9f; }
        else if (c >= 0xf0 && c <= 0xf4) { need = 3; value = c & 7; if (c === 0xf0) low = 0x90; if (c === 0xf4) high = 0x8f; }
        else result += '\ufffd';
      } else if (c < low || c > high) {
        result += '\ufffd'; need = 0; seen = 0; value = 0; low = 0x80; high = 0xbf; i--;
      } else {
        low = 0x80; high = 0xbf; value = (value << 6) | (c & 0x3f); seen++;
        if (seen === need) { result += String.fromCodePoint(value); need = 0; seen = 0; value = 0; }
      }
    }
    return result + (need ? '\ufffd' : '');
  }
}
module.exports = URLUTF8Decoder;
"""#
    private static let globals = #"""
import { URL, URLSearchParams } from './index.js';
const urlProperty = Object.getOwnPropertyDescriptor(globalThis, 'URL');
const paramsProperty = Object.getOwnPropertyDescriptor(globalThis, 'URLSearchParams');
if ((globalThis.URL !== undefined && globalThis.URL !== URL) ||
    (globalThis.URLSearchParams !== undefined && globalThis.URLSearchParams !== URLSearchParams)) {
  throw new Error('Existing URL globals cannot be replaced');
}
try {
  Object.defineProperty(globalThis, 'URL', { value: URL, configurable: true, writable: true });
  Object.defineProperty(globalThis, 'URLSearchParams', { value: URLSearchParams, configurable: true, writable: true });
} catch (error) {
  if (urlProperty) Object.defineProperty(globalThis, 'URL', urlProperty); else delete globalThis.URL;
  if (paramsProperty) Object.defineProperty(globalThis, 'URLSearchParams', paramsProperty); else delete globalThis.URLSearchParams;
  throw error;
}
"""#
}

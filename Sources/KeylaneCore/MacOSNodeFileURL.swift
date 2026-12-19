import Foundation

/// Experimental lexical file URL conversion. No filesystem access.
enum MacOSNodeFileURL {
    static let file = MacOSExtensionBuild.File(path: "node_modules/@keylane/node-url/index.js", body: Data(source.utf8))
    private static let source = #"""
'use strict';
// Experimental string-only POSIX conversion. Not exported as node:url.
function error(code, message, type = TypeError) { const e = new type(message); e.code = code; throw e; }
export function fileURLToPath(input, options) {
  if (typeof input !== 'string') error('ERR_INVALID_ARG_TYPE', 'A URL string is required');
  if (options !== undefined && (options === null || typeof options !== 'object')) error('ERR_INVALID_ARG_TYPE', 'options must be an object');
  if (options && options.windows === true) error('ERR_INVALID_ARG_VALUE', 'Windows file URLs are not supported');
  const text = input.trim().replace(/[\t\n\r]/g, '');
  const scheme = /^([a-zA-Z][a-zA-Z0-9+.-]*):/.exec(text);
  if (!scheme) error('ERR_INVALID_URL', 'Invalid URL');
  if (scheme[1].toLowerCase() !== 'file') error('ERR_INVALID_URL_SCHEME', 'URL must use file scheme');
  let raw = text.slice(scheme[0].length).replace(/\\/g, '/').split(/[?#]/, 1)[0];
  if (raw.startsWith('//')) {
    const slash = raw.indexOf('/', 2), authority = raw.slice(2, slash < 0 ? undefined : slash);
    raw = slash < 0 ? '/' : raw.slice(slash);
    let host;
    try { host = decodeURIComponent(authority).toLowerCase(); } catch (_) { error('ERR_INVALID_URL', 'Invalid URL'); }
    if (/[\/@:#?\[\]]/.test(host)) error('ERR_INVALID_URL', 'Invalid URL');
    if (host && host !== 'localhost') error('ERR_INVALID_FILE_URL_HOST', 'File URL host must be localhost or empty');
  }
  if (!raw.startsWith('/')) raw = '/' + raw;
  const segments = raw.split('/'), out = [];
  for (let i = 1; i < segments.length; i++) {
    const segment = segments[i];
    const dots = segment.replace(/%2e/ig, '.');
    if (dots === '.') { if (i === segments.length - 1) out.push(''); continue; }
    if (dots === '..') { if (out.length && !(out.length === 1 && /^[A-Za-z]:/.test(out[0]))) out.pop(); if (i === segments.length - 1) out.push(''); continue; }
    out.push(segment);
  }
  const encoded = '/' + out.join('/');
  if (/%2f/i.test(encoded)) error('ERR_INVALID_FILE_URL_PATH', 'Encoded slash is forbidden');
  return decodeURIComponent(encoded);
}

"""#
}

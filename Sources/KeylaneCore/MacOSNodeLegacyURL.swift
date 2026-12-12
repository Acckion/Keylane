import Foundation

/// Legacy URL compatibility atop the existing pure WHATWG implementation.
enum MacOSNodeLegacyURL {
    static let file = MacOSExtensionBuild.File(path: "node_modules/@keylane/node-url/legacy.js", body: Data(source.utf8))
    static func file(for semantics: MacOSNodeSemantics) -> MacOSExtensionBuild.File {
        #if KEYLANE_LOCAL_STORE_TEST
        if semantics == .tinycast {
            return .init(path: file.path, body: Data((trialParser + "\n" + formatter).utf8))
        }
        #endif
        return file
    }

    #if KEYLANE_LOCAL_STORE_TEST
    private static let trialParser = #"""
// Opt-in profile. Keep the host URL parser and its validation rules.
import core from './core.cjs';
const { URL, URLSearchParams } = core;

export function parse(input) {
  const result = new URL(input);
  // WHATWG search hides the empty '?' delimiter.
  const beforeHash = result.href.split('#', 1)[0];
  const index = beforeHash.indexOf('?');
  result.path = result.pathname + (index < 0 ? '' : beforeHash.slice(index));
  return result;
}
"""#
    #endif
    private static let source = parser + "\n" + formatter
    private static let parser = #"""
import core from './core.cjs';
import { parse as parseQuery } from '@keylane/node-querystring/index.js';
const { URL, URLSearchParams } = core;
export function parse(input, parseQueryString = false) {
  const value = new URL(input);
  const href = value.href;
  const marker = href.indexOf('?');
  const fragment = href.indexOf('#');
  const hasQuery = marker >= 0 && (fragment < 0 || marker < fragment);
  const query = hasQuery ? href.slice(marker + 1, fragment < 0 ? undefined : fragment) : null;
  value.path = value.pathname + (hasQuery ? "?" + query : "");
  value.query = parseQueryString ? parseQuery(query ?? '') : query;
  return value;
}
"""#
    private static let formatter = #"""
export function resolve(base, relative) { return new URL(relative, base).href; }
export function format(value) {
  if (value === null || typeof value !== 'object' || value instanceof URL) return String(value);
  let scheme = value.protocol || '';
  if (scheme && !scheme.endsWith(':')) scheme += ':';
  const useSlashes = value.slashes || ['http:', 'https:', 'ftp:', 'gopher:', 'file:', 'ws:', 'wss:'].includes(scheme);
  const user = value.auth ? String(value.auth) + '@' : '';
  const hostname = value.host ?? (value.hostname ? String(value.hostname) + (value.port ? ':' + value.port : '') : '');
  if (value.pathname != null && typeof value.pathname !== 'string') throw new TypeError('pathname must be a string');
  const path = (value.pathname ?? '').replace(/[?#]/g, char => encodeURIComponent(char));
  let query = '';
  if (value.query && typeof value.query === 'object') {
    const params = new URLSearchParams();
    for (const key of Object.keys(value.query)) {
      const item = value.query[key];
      if (Array.isArray(item)) { for (const part of item) params.append(key, part); }
      else params.append(key, item);
    }
    query = params.toString();
  }
  const search = value.search ?? (query ? '?' + query : '');
  return scheme + (useSlashes ? '//' : '') + user + hostname + path + search + (value.hash ?? '');
}
"""#
}

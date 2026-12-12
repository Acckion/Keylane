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
import core from './core.cjs';
const { URL, URLSearchParams } = core;
const scheme = /^[a-z][a-z0-9+.\-]*:/i;
function clean(value) {
  const text = String(value).replace(/[\t\r\n]/g, '');
  let begin = 0, end = text.length;
  while (begin < end && text.charCodeAt(begin) <= 32) begin++;
  while (end > begin && text.charCodeAt(end - 1) <= 32) end--;
  return text.slice(begin, end);
}

function pathSegments(value, file) {
  const parts = value.split('/');
  const stack = [];
  const floor = file && /^([a-z]:|[a-z]\|$)/i.test(parts[1]) ? 2 : 1;
  for (const part of parts) {
    const token = part.replace(/%2e/ig, '.');
    if (token === '..') {
      if (stack.length > floor) stack.pop();
    } else if (token !== '.') stack.push(part);
  }
  if (/^(\.|\.\.)$/.test(parts.at(-1).replace(/%2e/ig, '.'))) stack.push('');
  const path = stack.join('/') || '/';
  return file ? path.replace(/^\/([a-z])\|(?=\/|$)/i, '/$1:') : path;
}

// URL remains the authority for validating guest input. This projection only
// changes the initial spelling exposed by the legacy entry points.
function project(text, url) {
  const protocol = url.protocol;
  const file = protocol === 'file:';
  let rest = text.slice(text.indexOf(':') + 1);
  const split = marker => {
    const i = rest.indexOf(marker);
    if (i < 0) return '';
    const tail = rest.slice(i);
    rest = rest.slice(0, i);
    return tail;
  };
  const hash = split('#'), search = split('?');
  if (file) {
    rest = rest.replaceAll('\\', '/');
    if (!rest.startsWith('//')) rest = (rest.startsWith('/') ? '//' : '///') + rest;
    else if (/^\/\/[a-z][:|](?:\/|$)/i.test(rest)) rest = '/' + rest;
  }
  const hierarchical = rest.startsWith('//');
  const slash = rest.indexOf('/', hierarchical ? 2 : 0);
  const tail = slash < 0 ? '' : rest.slice(slash);
  const pathname = hierarchical ? pathSegments(tail || '/', file) : tail;
  const authority = hierarchical ? rest.slice(2, slash < 0 ? undefined : slash) : '';
  const at = authority.lastIndexOf('@');
  const name = authority.slice(at + 1);
  // Avoid presenting a different authority for browser-normalized inputs.
  const canonical = { pathname: url.pathname, search: url.search, href: url.href };
  if ((!hierarchical && url.hostname) || authority.includes('\\') || name.includes('%')) return canonical;
  const unicode = /[^\x00-\x7f]/.test(name);
  const hostname = unicode ? name.replace(/:[0-9]*$/, '').toLowerCase() : url.hostname;
  if (hierarchical && !name && url.hostname) return canonical;
  const host = hostname + (url.port ? ':' + url.port : '');
  const origin = hostname ? protocol + '//' + host : 'null';
  const credentials = at < 0 ? '' : authority.slice(0, at + 1);
  const prefix = hostname || file ? '//' + credentials + host : '';
  const href = [protocol, prefix, pathname, search, hash].join('');
  if (new URL(href).host !== url.host) return canonical;
  return { hostname, host, origin, pathname, search, hash, href };
}

export function parse(input) {
  const text = clean(input);
  const url = new URL(text);
  const initial = url.href;
  const fields = project(text, url);
  url.path = fields.pathname + fields.search;
  // Preserve the URL brand and searchParams. After edits, use the native
  // getters so the original projection cannot obscure a changed destination.
  const href = Object.getOwnPropertyDescriptor(URL.prototype, 'href').get;
  for (const [key, value] of Object.entries(fields)) {
    if (url[key] === value) continue;
    const native = Object.getOwnPropertyDescriptor(URL.prototype, key);
    Object.defineProperty(url, key, {
      configurable: true,
      get() { return href.call(this) === initial ? value : native.get.call(this); },
      set: native.set
    });
  }
  if (fields.href !== initial) {
    const serialize = function () { return this.href; };
    for (const key of ['toString', 'toJSON'])
      Object.defineProperty(url, key, { value: serialize, configurable: true, writable: true });
  }
  return url;
}

export function resolve(base, relative) {
  const ref = clean(relative);
  if (scheme.test(ref)) return parse(ref).href;
  const parent = parse(base);
  const start = parent.protocol;
  if (ref.startsWith('//')) return parse(start + ref).href;
  const prefix = start + '//' + parent.host;
  const path = parent.pathname;
  let target = ref;
  if (ref.startsWith('#')) target = path + parent.search + ref;
  else if (ref.startsWith('?')) target = path + ref;
  else if (!ref.startsWith('/')) target = path.slice(0, path.lastIndexOf('/') + 1) + ref;
  return parse(prefix + target).href;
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
export function resolve(base, relative) { return new URL(relative, base).href; }
"""#
    private static let formatter = #"""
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

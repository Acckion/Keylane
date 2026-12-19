import Foundation

/// Pure path operations. Relative resolution uses the virtual working directory, never host cwd.
enum MacOSNodePath {
    static let file = MacOSExtensionBuild.File(path: "node_modules/@keylane/node-path/index.js", body: Data(source.utf8))
    private static let source = #"""
'use strict';
function check(s) { if (typeof s !== 'string') throw new TypeError('path must be a string'); }
function normalize(s) {
  check(s); if (!s) return '.';
  const absolute = s[0] === '/', trailing = s.endsWith('/'), stack = [];
  for (const part of s.split('/')) {
    if (!part || part === '.') continue;
    if (part === '..') { if (stack.length && stack[stack.length - 1] !== '..') stack.pop(); else if (!absolute) stack.push(part); }
    else stack.push(part);
  }
  let result = (absolute ? '/' : '') + stack.join('/');
  if (!result) result = absolute ? '/' : '.';
  if (trailing && result !== '/') result += '/';
  return result;
}
function join(...parts) { parts.forEach(check); return normalize(parts.filter(Boolean).join('/')); }
function isAbsolute(s) { check(s); return s.startsWith('/'); }
const workingDirectory = typeof globalThis.keylane?.readSupport === 'function' ? '/support' : '/';
function resolve(...parts) {
  let path = '';
  for (let i = parts.length - 1; i >= -1; i--) {
    const part = i < 0 ? workingDirectory : parts[i]; check(part);
    if (part) path = part + '/' + path;
    if (part.startsWith('/')) break;
  }
  const result = normalize(path); return result.length > 1 && result.endsWith('/') ? result.slice(0, -1) : result;
}
/*! basename adapted from Node.js v25.9.0 lib/path.js (MIT):
// Copyright Joyent, Inc. and other Node contributors.
//
// Permission is hereby granted, free of charge, to any person obtaining a
// copy of this software and associated documentation files (the
// "Software"), to deal in the Software without restriction, including
// without limitation the rights to use, copy, modify, merge, publish,
// distribute, sublicense, and/or sell copies of the Software, and to permit
// persons to whom the Software is furnished to do so, subject to the
// following conditions:
//
// The above copyright notice and this permission notice shall be included
// in all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS
// OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
// MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN
// NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
// DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
// OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE
// USE OR OTHER DEALINGS IN THE SOFTWARE.
*/
function basename(path, suffix) {
    if (suffix !== undefined)
      check(suffix);
    check(path);

    let start = 0;
    let end = -1;
    let matchedSlash = true;

    if (suffix !== undefined && suffix.length > 0 && suffix.length <= path.length) {
      if (suffix === path)
        return '';
      let extIdx = suffix.length - 1;
      let firstNonSlashEnd = -1;
      for (let i = path.length - 1; i >= 0; --i) {
        const code = path.charCodeAt(i);
        if (code === 47) {
          // If we reached a path separator that was not part of a set of path
          // separators at the end of the string, stop now
          if (!matchedSlash) {
            start = i + 1;
            break;
          }
        } else {
          if (firstNonSlashEnd === -1) {
            // We saw the first non-path separator, remember this index in case
            // we need it if the extension ends up not matching
            matchedSlash = false;
            firstNonSlashEnd = i + 1;
          }
          if (extIdx >= 0) {
            // Try to match the explicit extension
            if (code === suffix.charCodeAt(extIdx)) {
              if (--extIdx === -1) {
                // We matched the extension, so mark this as the end of our path
                // component
                end = i;
              }
            } else {
              // Extension does not match, so our result is the entire path
              // component
              extIdx = -1;
              end = firstNonSlashEnd;
            }
          }
        }
      }

      if (start === end)
        end = firstNonSlashEnd;
      else if (end === -1)
        end = path.length;
      return path.slice(start, end);
    }
    for (let i = path.length - 1; i >= 0; --i) {
      if (path.charCodeAt(i) === 47) {
        // If we reached a path separator that was not part of a set of path
        // separators at the end of the string, stop now
        if (!matchedSlash) {
          start = i + 1;
          break;
        }
      } else if (end === -1) {
        // We saw the first non-path separator, mark this as the end of our
        // path component
        matchedSlash = false;
        end = i + 1;
      }
    }

    if (end === -1)
      return '';
    return path.slice(start, end);
  }

function dirname(s) {
  check(s); if (!s) return '.';
  const absolute = s.startsWith('/'); let end = s.length - 1;
  while (end >= 0 && s[end] === '/') end--;
  while (end >= 0 && s[end] !== '/') end--;
  if (end < 0) return absolute ? '/' : '.';
  if (end === 0) return '/';
  if (end === 1 && s[0] === '/') return '//';
  return s.slice(0, end);
}
function extname(s) {
  const b = basename(s), dot = b.lastIndexOf('.');
  if (dot < 0 || dot === 0 && b.indexOf('.', 1) < 0 || b === '..') return '';
  return b.slice(dot);
}
function relative(from, to) {
  const a = resolve(from).split('/').filter(Boolean), b = resolve(to).split('/').filter(Boolean);
  let i = 0; while (i < a.length && i < b.length && a[i] === b[i]) i++;
  return [...a.slice(i).map(() => '..'), ...b.slice(i)].join('/');
}
function parse(s) {
  check(s);
  const root = s.startsWith('/') ? '/' : '';
  let end = s.length;
  while (end > 0 && s[end - 1] === '/') end--;
  if (end === 0) return { root, dir: root, base: '', ext: '', name: '' };
  let start = s.lastIndexOf('/', end - 1) + 1;
  const base = s.slice(start, end), ext = s.slice(0, end) === '/..' ? '.' : extname(base);
  const dir = start === 0 ? '' : start === 1 ? root : s.slice(0, start - 1);
  return { root, dir, base, ext, name: base.slice(0, base.length - ext.length) };
}
function format(value) {
  if (value === null || typeof value !== 'object') throw new TypeError('pathObject must be an object');
  const dir = value.dir || value.root;
  const extension = value.ext && value.ext[0] !== '.' ? '.' + value.ext : value.ext || '';
  const base = value.base || (value.name || '') + extension;
  if (!dir) return base;
  return dir === value.root ? `${dir}${base}` : `${dir}/${base}`;
}
function toNamespacedPath(value) { return value; }
const path = { normalize, join, resolve, basename, dirname, extname, isAbsolute, relative, parse, format, toNamespacedPath, sep: '/', delimiter: ':' };
// Extensions may construct paths for multiple platforms at module load.
function normalizeWindows(value) {
  check(value);
  const s = value.replace(/\\/g, '/');
  const unc = /^\/\/([^/]+)\/+([^/]+)(?:\/|$)/.exec(s);
  const drive = /^[A-Za-z]:/.exec(s)?.[0] || '';
  const prefix = unc ? '//' + unc[1] + '/' + unc[2] : drive;
  const tail = unc ? '/' + s.slice(unc[0].length) : s.slice(drive.length);
  return (prefix + normalize(tail)).replace(/\//g, '\\');
}
function joinWindows(...parts) {
  parts.forEach(check);
  const items = parts.filter(Boolean);
  let joined = items.join('/');
  if (!/^[\\/]{2}[^\\/]/.test(items[0] || '')) joined = joined.replace(/^[\\/]+/, '/');
  return normalizeWindows(joined);
}
path.posix = path;
path.win32 = { normalize: normalizeWindows, join: joinWindows, sep: '\\', delimiter: ':',
  isAbsolute(value) { check(value); return /^(?:[A-Za-z]:)?[\\/]/.test(value); }, posix: path };
path.win32.win32 = path.win32;
module.exports = path;

"""#
}

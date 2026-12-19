import Foundation

/// Registry-only createRequire for explicitly bundled reviewed modules.
package enum MacOSNodeModule {
    static let root = "node_modules/@keylane/node-module"
    package static let file = MacOSExtensionBuild.File(path: root + "/index.cjs", body: Data(source.utf8))
    private static let source = #"""
const registry = new Map();
function add(name, loader, nodeAlias = true) {
  const entry = { loader, loaded: false, value: undefined };
  registry.set(name, entry);
  if (nodeAlias) registry.set('node:' + name, entry);
}
if (__KL_PATH__) add('path', () => require('path'));
if (__KL_OS__) add('os', () => require('os'));
if (__KL_UTIL__) add('util', () => require('util'));
if (__KL_UTIL_TYPES__) add('util/types', () => require('util/types'));
if (__KL_PROCESS__) add('process', () => require('process'));
if (__KL_CONSOLE__) add('console', () => require('console'));
if (__KL_BUFFER__) add('buffer', () => require('buffer'));
if (__KL_EVENTS__) add('events', () => require('events'));
if (__KL_STREAM__) add('stream', () => require('stream'));
if (__KL_STREAM_PROMISES__) add('stream/promises', () => require('stream/promises'));
if (__KL_CRYPTO__) add('crypto', () => require('crypto'));
if (__KL_ZLIB__) add('zlib', () => require('zlib'));
if (__KL_DGRAM__) add('dgram', () => require('dgram'));
if (__KL_HTTP__) { add('http', () => require('http')); add('https', () => require('https')); }
if (__KL_ASSERT__) add('assert', () => require('assert'));
if (__KL_ASSERT_STRICT__) add('assert/strict', () => require('assert/strict'));
if (__KL_DIAGNOSTICS__) add('diagnostics_channel', () => require('diagnostics_channel'));
if (__KL_STRING_DECODER__) add('string_decoder', () => require('string_decoder'));
if (__KL_PUNYCODE__) add('punycode', () => require('punycode'));
if (__KL_QUERYSTRING__) add('querystring', () => require('querystring'));
if (__KL_ASYNC_HOOKS__) add('async_hooks', () => require('async_hooks'));
if (__KL_URL__) add('url', () => require('url'));
if (__KL_FS__) add('fs', () => require('fs'));
if (__KL_FS_PROMISES__) add('fs/promises', () => require('fs/promises'));
if (__KL_TIMERS__) { add('timers', () => require('timers')); add('timers/promises', () => require('timers/promises')); }
if (__KL_REACT__) add('react', () => require('react'), false);
if (__KL_REACT_JSX__) add('react/jsx-runtime', () => require('react/jsx-runtime'), false);
if (__KL_REACT_JSX_DEV__) add('react/jsx-dev-runtime', () => require('react/jsx-dev-runtime'), false);
if (__KL_RAYCAST__) add('@raycast/api', () => require('@raycast/api'), false);
const cache = {};
function fromRegistry(request) {
  const key = String(request); let entry = registry.get(key);
  const restrictedSubpaths = ['react/jsx-runtime', 'react/jsx-dev-runtime', 'fs/promises', 'node:fs/promises'];
  if (!entry && !restrictedSubpaths.includes(key)) { const root = key.startsWith('@') ? key.split('/').slice(0, 2).join('/') : key.split('/')[0]; entry = registry.get(root); }
  if (!entry) throw new Error(`Cannot find module '${key}'`);
  if (!entry.loaded) {
    entry.value = entry.loader();
    entry.loaded = true;
  }
  return entry.value;
}
fromRegistry.resolve = value => String(value);
fromRegistry.cache = cache;
function createRequire() { return fromRegistry; }
exports.createRequire = createRequire;
add('module', () => exports);
"""#
}

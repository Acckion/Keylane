import Foundation

/// Build-time only. The guest never selects its own profile. The staged bytes
/// bind the behavior to the existing project digest and installation receipt.
enum MacOSNodeSemantics {
    case node
    #if KEYLANE_LOCAL_STORE_TEST
    case tinycast

    // Only catalog trials default to Tinycast. Offline imports keep explicit opt-in.
    static func storeProfile(local: Bool, environment: [String: String]) -> Self {
        guard local else { return .node }
        guard environment["KEYLANE_LOCAL_NODE_SEMANTICS"] != nil else { return .tinycast }
        return select(local: true, environment: environment)
    }

    static func select(local: Bool, environment: [String: String]) -> Self {
        local && environment["KEYLANE_LOCAL_NODE_SEMANTICS"] == "tinycast" ? .tinycast : .node
    }
    #endif

    // Only the local trial reports the fixed SDK and text size of fc3eb71a.
    func environmentDisplay(view: Bool) -> (version: String, size: String) {
        #if KEYLANE_LOCAL_STORE_TEST
        if self == .tinycast {
            return (#""2.0.3""#, view ? #" textSize: "medium","# : #""medium""#)
        }
        #endif
        // View inherits textSize from the identity spread.
        return view ? (#"host.identity?.raycastVersion ?? "0.0.0""#, "")
                    : (#"invocation.raycastVersion ?? "0.0.0""#, "invocation.textSize")
    }

    // The trial host hides the window regardless of valid navigation options.
    // Keep validation before normalization and the default adapter bytes intact.
    var closeWindowOptionsExpression: String {
        #if KEYLANE_LOCAL_STORE_TEST
        if self == .tinycast { return "(closeOptions(options), closeOptions({ clearRootSearch: false, popToRootType: 'default' }))" }
        #endif
        return "closeOptions(options)"
    }

    var assertionFiles: [MacOSExtensionBuild.File] {
        #if KEYLANE_LOCAL_STORE_TEST
        if self == .tinycast {
            return [.init(path: MacOSNodeAssert.file.path, body: Data(Self.assertions.utf8)),
                    MacOSNodeAssert.strictFile,
                    .init(path: MacOSNodeAssert.root + "/standard.js", body: Data(MacOSNodeAssert.source(util: "standard.js").utf8))]
        }
        #endif
        return [MacOSNodeAssert.file, MacOSNodeAssert.strictFile]
    }

    var queryFile: MacOSExtensionBuild.File {
        #if KEYLANE_LOCAL_STORE_TEST
        if self == .tinycast {
            return .init(path: MacOSNodeQueryString.file.path, body: Data(Self.query.utf8))
        }
        #endif
        return MacOSNodeQueryString.file
    }

    #if KEYLANE_LOCAL_STORE_TEST
    private static let assertions = #"""
'use strict';

// Optional compatibility profile. Keep the normal Node assertion module separate.
function assert(condition, reason) {
  if (condition) return;
  throw new Error(reason || 'Assertion failed');
}

function comparison(predicate, mismatch) {
  return (left, right, reason) => {
    const result = predicate(left, right);
    // The diagnostic also coerces operands on success unless a message is supplied.
    const diagnostic = reason || [`${left}`, mismatch, `${right}`].join(' ');
    assert(result, diagnostic);
  };
}

Object.assign(assert, {
  ok: assert,
  equal: comparison((x, y) => x == y, '!='),
  strictEqual: comparison((x, y) => x === y, '!=='),
  notStrictEqual: comparison((x, y) => x !== y, '==='),
  deepStrictEqual(left, right, reason) {
    const encoded = JSON.stringify(left);
    if (encoded !== JSON.stringify(right)) assert(false, reason || 'not deeply equal');
  },
  fail(reason) {
    assert(false, reason);
  },
  throws(operation, reason) {
    // Any synchronous throw counts, including undefined. No matcher overload.
    try { operation(); } catch { return; }
    assert(false, reason || 'Missing expected exception');
  }
});
// Keep the independent assert/strict entry and Node-only exports available.
const standard = require('./standard.js');
Object.defineProperties(assert, {
  strict: { value: standard.strict },
  AssertionError: { value: standard.AssertionError },
  notDeepStrictEqual: { value: standard.notDeepStrictEqual }
});
module.exports = assert;
"""#

    private static let query = #"""
'use strict';

const { URLSearchParams } = require('@keylane/node-url/core.cjs');
// Decode each field independently. A malformed escape preserves the original
// field, including any plus signs and valid escapes next to it.
function decodeField(raw) {
    if (!/[+%]/.test(raw)) return raw;
    try { return decodeURIComponent(raw.replace(/\+/g, ' ')); }
    catch (_) { return raw; }
}
const parse = input => {
    const fields = Object.create(null);
    const text = input ? String(input) : '';
    let start = text.startsWith('??') ? 2 : text.startsWith('?') ? 1 : 0;
    while (start < text.length) {
        const end = text.indexOf('&', start);
        const part = text.slice(start, end < 0 ? text.length : end);
        if (part) {
            const split = part.indexOf('=');
            const key = decodeField(split < 0 ? part : part.slice(0, split));
            const value = split < 0 ? '' : decodeField(part.slice(split + 1));
            // Match inherited-name accumulation without assigning through __proto__
            // or appending values to an array owned by another object.
            if (Object.hasOwn(fields, key)) {
                const prior = fields[key];
                if (Array.isArray(prior)) prior.push(value);
                else fields[key] = [prior, value];
            } else if (key === '__proto__') {
                Object.defineProperty(fields, key, {
                    value: [Object.prototype, value], writable: true, configurable: true
                });
            } else {
                const inherited = Object.getOwnPropertyDescriptor(Object.prototype, key)?.value;
                fields[key] = inherited === undefined ? value : [inherited, value];
            }
        }
        if (end < 0) break;
        start = end + 1;
    }
    return fields;
};

function stringify(input) {
    const pairs = new URLSearchParams();
    // Validate before WHATWG converts unpaired surrogates to replacement characters.
    for (const key of Object.keys(input || {})) {
        const value = input[key];
        for (const item of Array.isArray(value) ? value : [value]) {
            const text = String(item);
            encodeURIComponent(key);
            encodeURIComponent(text);
            pairs.append(key, text);
        }
    }
    return pairs.toString();
}

module.exports = Object.freeze({
    parse, stringify, decode: parse, encode: stringify, escape: encodeURIComponent, unescape: decodeURIComponent
});
"""#
    #endif
}

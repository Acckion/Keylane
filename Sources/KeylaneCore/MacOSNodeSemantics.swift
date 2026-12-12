import Foundation

/// Build-time only. The guest never selects its own profile. The staged bytes
/// bind the behavior to the existing project digest and installation receipt.
enum MacOSNodeSemantics {
    case node
    #if KEYLANE_LOCAL_STORE_TEST
    case tinycast

    static func select(local: Bool, environment: [String: String]) -> Self {
        local && environment["KEYLANE_LOCAL_NODE_SEMANTICS"] == "tinycast" ? .tinycast : .node
    }
    #endif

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
function parse(input) {
    const fields = Object.create(null);
    const text = input ? String(input) : '';
    // The form parser also consumes one leading question mark.
    const pairs = new URLSearchParams(text.replace(/^\?/, ''));
    for (const [key, value] of pairs) {
        const previous = fields[key];
        if (previous === undefined) fields[key] = value;
        else if (typeof previous === 'string') fields[key] = [previous, value];
        else previous.push(value);
    }
    return fields;
}

function stringify(input) {
    const pairs = new URLSearchParams();
    for (const [key, value] of Object.entries(input ?? {})) {
        if (!Array.isArray(value)) pairs.append(key, value);
        else for (const item of value) pairs.append(key, item);
    }
    return pairs.toString();
}

module.exports = Object.freeze({
    parse, stringify, decode: parse, encode: stringify, escape: encodeURIComponent, unescape: decodeURIComponent
});
"""#
    #endif
}

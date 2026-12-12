import Foundation

/// Independent assertion bridge for extensions. Deep comparison shares the bounded util implementation.
enum MacOSNodeAssert {
    static let root = "node_modules/@keylane/node-assert"
    static let file = MacOSExtensionBuild.File(path: root + "/index.js", body: Data(source.utf8))
    static let strictFile = MacOSExtensionBuild.File(path: root + "/strict.cjs", body: Data(strictSource.utf8))
    private static let strictSource = #"""
module.exports = require('./index.js').strict;
"""#
    private static let source = source(util: "index.js")
    static func source(util: String) -> String {
        #"""
import { isDeepStrictEqual } from '@keylane/node-util/\#(util)';
export class AssertionError extends Error {
  constructor({ actual, expected, operator, message }) {
    super(message === undefined ? (operator === 'fail' ? 'Failed' : 'Assertion failed') : String(message));
    this.name = 'AssertionError';
    this.code = 'ERR_ASSERTION';
    this.actual = actual;
    this.expected = expected;
    this.operator = operator;
    this.generatedMessage = message === undefined;
  }
}
function failure(actual, expected, operator, message) {
  if (message instanceof Error) throw message;
  throw new AssertionError({ actual, expected, operator, message });
}
export function ok(value, message) {
  if (arguments.length === 0) {
    const error = new AssertionError({ actual: undefined, expected: true, operator: '==' });
    error.message = 'No value argument passed to `assert.ok()`';
    throw error;
  }
  if (!value) failure(value, true, '==', message ?? undefined);
}
function requirePair(count) {
  if (count >= 2) return;
  const error = new TypeError('The "actual" and "expected" arguments must be specified');
  error.code = 'ERR_MISSING_ARGS';
  throw error;
}
export function equal(actual, expected, message) {
  requirePair(arguments.length);
  if (actual != expected && !(Number.isNaN(actual) && Number.isNaN(expected))) failure(actual, expected, '==', message);
}
export function strictEqual(actual, expected, message) {
  requirePair(arguments.length);
  if (!Object.is(actual, expected)) failure(actual, expected, 'strictEqual', message);
}
export function notStrictEqual(actual, expected, message) {
  requirePair(arguments.length);
  if (Object.is(actual, expected)) failure(actual, expected, 'notStrictEqual', message);
}
export function deepStrictEqual(actual, expected, message) {
  requirePair(arguments.length);
  if (!isDeepStrictEqual(actual, expected)) failure(actual, expected, 'deepStrictEqual', message);
}
export function fail(message) { failure(undefined, undefined, 'fail', message); }
export function throws(block, expected, message) {
  if (typeof block !== 'function') { const error = new TypeError('The input must be a function'); error.code = 'ERR_INVALID_ARG_TYPE'; throw error; }
  let threw = false, caught;
  try { block(); } catch (error) { threw = true; caught = error; }
  if (typeof expected === 'string' && arguments.length === 2) {
    if (threw && (caught === expected || (caught !== null && typeof caught === 'object' && caught.message === expected))) {
      const error = new TypeError('The expected exception and the assertion message are identical');
      error.code = 'ERR_AMBIGUOUS_ARGUMENT';
      throw error;
    }
    message = expected;
    expected = undefined;
  }
  if (expected != null && typeof expected !== 'object' && typeof expected !== 'function') {
    const error = new TypeError('Invalid expected exception'); error.code = 'ERR_INVALID_ARG_TYPE'; throw error;
  }
  const checkFailed = () => {
    throw new AssertionError({ actual: caught, expected, operator: 'throws', message: message ? String(message) : undefined });
  };
  if (!threw) {
    const name = expected?.name;
    const label = typeof name === 'string' && name ? ' (' + name + ')' : '';
    const suffix = message ? ': ' + String(message) : '.';
    throw new AssertionError({ actual: undefined, expected, operator: 'throws', message: 'Missing expected exception' + label + suffix });
  }
  if (expected == null) return;
  if (expected instanceof RegExp) { if (expected.test(String(caught))) return; checkFailed(); }
  if (typeof expected === 'function') {
    if (expected.prototype && caught instanceof expected) return;
    // Error constructors require an instance match; predicates may approve the value.
    if (expected.prototype instanceof Error || expected === Error) checkFailed();
    if (expected(caught) === true) return;
    checkFailed();
  }
  if (expected !== null && typeof expected === 'object') {
    if (caught === null || (typeof caught !== 'object' && typeof caught !== 'function')) checkFailed();
    const keys = Object.keys(expected);
    if (expected instanceof Error) for (const key of ['name', 'message']) if (!keys.includes(key)) keys.push(key);
    if (!keys.length) { const error = new TypeError('Expected exception object cannot be empty'); error.code = 'ERR_INVALID_ARG_VALUE'; throw error; }
    if (keys.every(key => key in caught && (expected[key] instanceof RegExp && typeof caught[key] === 'string' ? expected[key].test(caught[key]) : isDeepStrictEqual(caught[key], expected[key])))) return;
    checkFailed();
  }
  throw new TypeError('Invalid expected exception');
}
export function notDeepStrictEqual(actual, expected, message) {
  requirePair(arguments.length);
  if (isDeepStrictEqual(actual, expected)) failure(actual, expected, 'notDeepStrictEqual', message);
}
export function strict(value, message) { return arguments.length ? ok(value, message) : ok(); }
Object.assign(strict, { ok, fail, equal: strictEqual, notEqual: notStrictEqual,
  deepEqual: deepStrictEqual, notDeepEqual: notDeepStrictEqual,
  strictEqual, notStrictEqual, deepStrictEqual, notDeepStrictEqual, throws, AssertionError, strict });
Object.assign(ok, { ok, equal, strictEqual, notStrictEqual, deepStrictEqual, notDeepStrictEqual, fail, throws, AssertionError, strict });
export default ok;
"""#
    }
}

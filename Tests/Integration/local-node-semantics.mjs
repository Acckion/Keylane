// Synthetic guest for all three local command modes with KEYLANE_LOCAL_NODE_SEMANTICS=tinycast.
import assertion, { ok } from "node:assert";
import ordinary from "assert";
import strict from "assert/strict";
import query from "querystring";
import { parse, stringify, unescape } from "node:querystring";

export async function check() {
  function rejects(operation, message) {
    try { operation(); } catch (error) {
      if (error.constructor === Error && error.message === message) return;
      throw error;
    }
    throw new Error("Missing failure: " + message);
  }
  if (ordinary !== assertion || assertion !== ok || query.parse !== parse) throw new Error("alias");
  rejects(() => ok(false), "Assertion failed");
  assertion.equal(1, "1");
  rejects(() => assertion.equal(NaN, NaN), "NaN != NaN");
  assertion.strictEqual(-0, 0);
  rejects(() => assertion.strictEqual(NaN, NaN), "NaN !== NaN");
  assertion.notStrictEqual(NaN, NaN);
  strict.equal(NaN, NaN);
  rejects(() => assertion.deepStrictEqual({ a: 1, b: 2 }, { b: 2, a: 1 }), "not deeply equal");
  rejects(() => assertion.fail("fixture"), "fixture");
  let calls = 0;
  assertion.throws(() => { calls++; throw undefined; }, /ignored/);
  if (calls !== 1) throw new Error("callback count");
  rejects(() => assertion.throws(() => {}), "Missing expected exception");
  const malformed = parse("??left=%20+%ZZ&right=a+b&k=%E0&k=%2B");
  if (malformed.left !== "%20+%ZZ" || malformed.right !== "a b" ||
      JSON.stringify(malformed.k) !== '["%E0","+"]') throw new Error("field decoding");
  if (stringify({v: Symbol("x")}) !== "v=Symbol%28x%29") throw new Error("symbol coercion");
  let rejected = false;
  try { stringify({v: "\ud800"}); } catch (error) { rejected = error instanceof URIError; }
  if (!rejected) throw new Error("invalid surrogate");
  const fields = parse("?k=a+b&k=%2B&__proto__=own");
  if (Object.getPrototypeOf(fields) !== null || fields.__proto__ !== "own" ||
      JSON.stringify(fields.k) !== '["a b","+"]') throw new Error("parse");
  if (stringify({ k: ["a b", "+", null, undefined] }) !== "k=a+b&k=%2B&k=null&k=undefined")
    throw new Error("stringify");
  try { unescape("%zz"); } catch (error) { if (error instanceof URIError) return; throw error; }
  throw new Error("malformed encoding accepted");
}

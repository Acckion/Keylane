// Synthetic guest for all three local command modes with KEYLANE_LOCAL_NODE_SEMANTICS=tinycast.
import assertion, { ok } from "node:assert";
import { Buffer as Bytes } from "node:buffer";
import { Buffer as AliasBytes } from "buffer";
import ordinary from "assert";
import strict from "assert/strict";
import query from "querystring";
import { parse, stringify, unescape } from "node:querystring";

export async function check() {
  const bytes = Bytes.alloc(4, "AB");
  if (Bytes !== AliasBytes || bytes.toString("hex") !== "41414141" ||
      bytes.write("é", 1, 1) !== 1 || bytes.write("a", 2, 2) !== 2 ||
      bytes.toString("hex", -3) !== "c36141" || bytes.toString("ascii", 1, 2) !== "Ã" ||
      Bytes.from("aZb1ca", "hex").toString("hex") !== "ab1c" ||
      !Bytes.isBuffer(new Uint8Array(1)) || Bytes.byteLength(new Uint16Array(3)) !== 3 ||
      Bytes.allocUnsafe(-1).length !== 0 || Bytes.allocUnsafeSlow(-1).length !== 0 ||
      bytes.equals(Array.from(bytes))) throw new Error("Buffer profile");
  for (const [input, expected] of [[new Uint16Array(1), TypeError], [new Uint8Array(1048577), RangeError]]) {
    let rejected = false;
    try { Bytes.from(input); } catch (error) { rejected = error instanceof expected; }
    if (!rejected) throw new Error("Buffer input");
  }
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
  let constructorError;
  try { new parse("key=value"); } catch (error) { constructorError = error; }
  if (!(constructorError instanceof TypeError) || Object.hasOwn(parse, "prototype"))
    throw new Error("parse must be non-constructible");
  const malformed = parse("??left=%20+%ZZ&right=a+b&k=%E0&k=%2B");
  if (malformed.left !== "%20+%ZZ" || malformed.right !== "a b" ||
      JSON.stringify(malformed.k) !== '["%E0","+"]') throw new Error("field decoding");
  if (stringify({v: Symbol("x")}) !== "v=Symbol%28x%29") throw new Error("symbol coercion");
  let rejected = false;
  try { stringify({v: "\ud800"}); } catch (error) { rejected = error instanceof URIError; }
  if (!rejected) throw new Error("invalid surrogate");
  if (query.parse !== parse || parse.length !== 1) throw new Error("parse alias or arity");
  // The trial exposes the reference's inherited first values and enumerable keys.
  const isolated = parse("??%5F_proto__=a&__proto__=b&constructor=c&%63onstructor=d&toString=e&toString=f");
  if (Object.getPrototypeOf(isolated) !== null || Object.keys(isolated).join() !== "constructor,toString")
    throw new Error("query field isolation");
  for (const [key, first, values] of [["__proto__", Object.prototype, ["a", "b"]],
      ["constructor", Object, ["c", "d"]], ["toString", Object.prototype.toString, ["e", "f"]]]) {
    if (isolated[key][0] !== first || JSON.stringify(isolated[key].slice(1)) !== JSON.stringify(values))
      throw new Error("query inherited key " + key);
  }
  const nested = parse("???q=x=y&%3Fq=+%2B&&=a&=b&bare", ";", ":", {
    maxKeys: 1, get decodeURIComponent() { throw new Error("unexpected decoder lookup"); }
  });
  if (JSON.stringify(nested["?q"]) !== '["x=y"," +"]' ||
      JSON.stringify(nested[""]) !== '["a","b"]' || nested.bare !== "")
    throw new Error("query prefix, empty fields or options");
  const fields = parse("?k=a+b&k=%2B&__proto__=own");
  if (Object.getPrototypeOf(fields) !== null || fields.__proto__[1] !== "own" ||
      JSON.stringify(fields.k) !== '["a b","+"]') throw new Error("parse");
  if (stringify({ k: ["a b", "+", null, undefined] }) !== "k=a+b&k=%2B&k=null&k=undefined")
    throw new Error("stringify");
  try { unescape("%zz"); } catch (error) { if (error instanceof URIError) return; throw error; }
  throw new Error("malformed encoding accepted");
}

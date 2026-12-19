// Run only in an isolated fallback realm. No real shared memory or threads.
export async function check() {
  function same(actual, expected, label) {
    if (actual !== expected) throw new Error(label + ': got ' + String(actual) + ', expected ' + String(expected));
  }
  function fails(type, label, fn) {
    try { fn(); } catch (e) {
      if (e instanceof type) return;
      throw new Error(label + ': wrong exception ' + String(e));
    }
    throw new Error(label + ': did not throw');
  }
  same(SharedArrayBuffer, ArrayBuffer, 'ordinary buffer alias');
  same(typeof globalThis.Worker, 'undefined', 'no global worker');
  const bytes = new SharedArrayBuffer(24);
  same(Object.prototype.toString.call(bytes), '[object ArrayBuffer]', 'ordinary buffer brand');
  const ints = new Int32Array(bytes, 4, 2);
  const big = new BigInt64Array(bytes, 16, 1);
  Atomics.store(ints, 1, -1);
  Atomics.store(big, 0, -1n);
  same(Atomics.notify(ints, 1), 0, 'no shared waiters');
  const wait = Atomics.wait;
  same(wait.length, 4, 'arity');
  fails(TypeError, 'non-constructor', () => new wait(ints, 1, -1, 0));
  same('prototype' in wait, false, 'no prototype');

  let order = '';
  const step = (key, result) => ({valueOf() { order += key; return result; }});
  for (const view of [null, {}, bytes, new DataView(bytes), new Int8Array(1),
                      new Uint32Array(1), new BigUint64Array(1), new Float32Array(1)]) {
    fails(TypeError, 'invalid view', () => wait(view, step('i', 0), step('v', 0), step('t', 0)));
  }
  same(order, '', 'reject view before conversion');
  for (const index of [-1, 2, Infinity, -Infinity]) {
    order = '';
    fails(RangeError, 'view bounds ' + index, () => wait(ints, step('i', index), step('v', 0), step('t', 0)));
    same(order, 'i', 'bounds before value');
  }
  order = '';
  same(wait(ints, step('i', '1.8'), step('v', 4294967295), step('t', -1)), 'timed-out', 'signed wrap');
  same(order, 'ivt', 'each conversion exactly once');
  order = '';
  fails(TypeError, 'number as bigint', () => wait(big, step('i', 0), step('v', 1), step('t', 0)));
  same(order, 'iv', 'value before timeout');
  fails(TypeError, 'bigint index', () => wait(ints, 0n, 0, 0));
  fails(TypeError, 'bigint as number', () => wait(ints, 0, 0n, 0));
  fails(TypeError, 'bigint timeout even on mismatch', () => wait(ints, 1, 0, 1n));
  fails(TypeError, 'symbol timeout', () => wait(ints, 1, 0, Symbol()));
  fails(SyntaxError, 'invalid bigint text', () => wait(big, 0, 'bad', 0));
  same(wait(big, NaN, '18446744073709551615', 0), 'timed-out', 'signed 64-bit wrap');
  same(wait(big, 0, 0n, 275.5), 'not-equal', 'bigint mismatch');
  same(wait(ints, -0.8, 0, -Infinity), 'timed-out', 'negative fraction truncates to zero');
  same(wait(ints, 0, 0, {valueOf() { ints[0] = 9; return 0; }}), 'not-equal', 'reload after timeout conversion');
  same(wait(ints, 0, 7, {valueOf() { ints[0] = 7; return 0; }}), 'timed-out', 'conversion creates match');
  for (const limit of [undefined, NaN, Infinity, 'bad']) {
    same(wait(ints, 0, 8, limit), 'not-equal', 'mismatch beats infinite timeout');
    fails(TypeError, 'matching infinite timeout', () => wait(ints, 0, 7, limit));
  }
  fails(TypeError, 'omitted timeout', () => wait(ints, 0, 7));
  for (const [view, expected, ms] of [[ints, 7, 15], [big, -1n, 275.5]]) {
    const start = Date.now();
    same(wait(view, 0, expected, String(ms)), 'timed-out', 'finite ' + ms);
    same(Date.now() - start >= ms - 4, true, 'elapsed ' + ms);
    same(Atomics.load(view, 0), expected, 'unchanged cell');
  }
  same(wait(ints, 0, 8, Number.MAX_VALUE), 'not-equal', 'large finite mismatch');
}

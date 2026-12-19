import { randomBytes, randomFillSync } from 'node:crypto';
import { Buffer } from 'node:buffer';

export async function check() {
  function expect(ok, label) { if (!ok) throw Error('random: ' + label); }
  function rejects(fn, kind) {
    try { fn(); } catch (error) { if (error.name === kind) return; throw error; }
    throw Error('random: expected ' + kind);
  }
  for (const [input, count] of [[3.9, 3], [' 0x10 ', 16], ['2e1', 20], [true, 1],
    [null, 0], [undefined, 0], ['invalid', 0], [-3, 0], [NaN, 0]]) {
    const bytes = randomBytes(input);
    expect(Buffer.isBuffer(bytes) && bytes.length === count, 'primitive size ' + input);
  }
  let synchronous = true, calls = 0;
  const result = randomBytes('3.9', (err, value) => {
    if (!synchronous && err === null && Buffer.isBuffer(value) && value.length === 3) calls++;
  });
  synchronous = false;
  await Promise.resolve();
  await Promise.resolve();
  expect(result === undefined && calls === 1, 'asynchronous callback');
  rejects(() => randomBytes('4294967297'), 'RangeError');
  const large = randomBytes('262145');
  expect(Buffer.isBuffer(large) && large.length === 262145 && large.subarray(262144).length === 1,
    'multi-block random buffer');
  expect(randomBytes(1048576).length === 1048576, 'inclusive cap');
  rejects(() => randomBytes(1048577), 'RangeError');
  rejects(() => randomBytes(3, true), 'TypeError');
  const words = new Uint16Array(9).fill(999);
  const slice = words.subarray(1, 8);
  expect(randomFillSync(slice, 1, 2) === slice && words[0] === 999 && words[8] === 999 &&
    slice.every(n => n <= 255), 'whole typed window, one byte per element');
  expect(randomFillSync(new Uint8Array(0)).length === 0, 'empty fill');
  rejects(() => randomFillSync(slice, 6, 2), 'RangeError');
  rejects(() => randomFillSync(new DataView(words.buffer)), 'TypeError');
  const backing = new Uint16Array(262147).fill(999);
  const window = backing.subarray(1, -1);
  expect(randomFillSync(window, 0, 1) === window && window.every(n => n <= 255) &&
    backing[0] === 999 && backing[262146] === 999, 'multi-block fill and guards');
  rejects(() => randomFillSync(new Uint16Array(524289), 0, 1), 'RangeError');
}

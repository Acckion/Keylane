// Local trial guest; supply a synthetic /assets/sample containing one UTF-8 "x".
import fs from 'node:fs';
import { access } from 'fs/promises';
import { Buffer } from 'node:buffer';
import { gunzipSync, gunzip, createGunzip } from 'node:zlib';
import { timingSafeEqual, createHmac, randomBytes, randomFillSync } from 'crypto';
import { parse, resolve, URL } from 'node:url';

export async function check() {
  function expect(value, label) { if (!value) throw new Error(label); }
  async function rejects(fn, code) {
    try { await fn(); } catch (error) {
      if (error.code === code || error.name === code) return;
      throw error;
    }
    throw new Error('Expected ' + code);
  }
  const path = '/assets/sample';
  fs.accessSync(path, fs.constants.W_OK);
  await access(path, fs.constants.X_OK);
  let synchronous = true;
  const checked = new Promise((resolve, reject) => fs.access(path, 7, error => {
    if (synchronous || error) reject(error || Error('callback timing'));
    else resolve();
  }));
  synchronous = false;
  await checked;
  await rejects(() => access('/assets/not-present'), 'ENOENT');
  await rejects(() => fs.accessSync('/assets/../private'), 'ENOENT');
  await rejects(() => fs.writeFileSync(path, 'y'), 'EACCES');
  expect(fs.readFileSync(path, 'utf8') === 'x', 'asset unchanged');

  const url = parse('https://bücher.example/a b?x=1#f');
  expect(url instanceof URL && url.host === 'bücher.example' && url.path === '/a b?x=1', 'legacy URL');
  url.href = 'https://new.example/z';
  expect(url.host === 'new.example' && String(url) === 'https://new.example/z', 'URL edit');
  expect(resolve('bad base', 'https://example.test') === 'https://example.test/', 'absolute');
  expect(resolve('https://a.test/b/c?x#y', '') === 'https://a.test/b/', 'empty');
  expect(resolve('https://a.test/b/c', './a b') === 'https://a.test/b/a b', 'spaces');
  await rejects(() => resolve('/relative', 'x'), 'TypeError');

  const first = '1f8b08000000000000134bcc29c84804006a39e0d005000000';
  const second = '1f8b08000000000000134b4a2d4904006304918f04000000';
  const bytes = Buffer.from(first + second, 'hex');
  expect(gunzipSync(bytes).toString() === 'alpha', 'sync member');
  const result = await new Promise((resolve, reject) =>
    gunzip(bytes, (error, out) => error ? reject(error) : resolve(out)));
  expect(result.toString() === 'alpha', 'callback member');
  const streamed = await new Promise((resolve, reject) => {
    const stream = createGunzip(), chunks = [];
    stream.on('data', value => chunks.push(Buffer.from(value)));
    stream.on('error', reject);
    stream.on('end', () => resolve(Buffer.concat(chunks)));
    stream.write(bytes.subarray(0, 12));
    stream.end(bytes.subarray(12));
  });
  expect(streamed.toString() === 'alpha', 'stream member');
  const array = Array.from(bytes);
  const wrap = data => ({ type: 'Buffer', data });
  expect(gunzipSync(array).toString() === 'alpha', 'array member');
  const iterable = [0];
  iterable[Symbol.iterator] = function* () { yield* array; };
  expect(gunzip(iterable) === undefined, 'omitted callback');
  expect(gunzipSync(wrap(iterable), {chunkSize: 128}).toString() === 'alpha', 'serialized iterator');
  const decoded = await new Promise((resolve, reject) => gunzip(iterable, (err, value) => err ? reject(err) : resolve(value)));
  expect(decoded.toString() === 'alpha', 'callback iterator');
  await rejects(() => gunzipSync(wrap(new Array(262145))), 'ERR_BUFFER_TOO_LARGE');
  const events = [];
  await new Promise((resolve, reject) => {
    const stream = createGunzip();
    stream.on('error', reject);
    for (const event of ['finish', 'data', 'end']) stream.on(event, () => events.push(event));
    stream.on('close', () => { events.push('close'); resolve(); });
    stream.write(wrap(array.slice(0, 9)), () => events.push('write'));
    events.push('wrote');
    stream.end(array.slice(9), error => events.push(error === null ? 'done' : 'bad'));
    events.push('returned');
    Promise.resolve().then(() => events.push('tick'));
  });
  expect(events.join(',') === 'write,wrote,finish,done,returned,data,end,close,tick', 'gunzip event order');
  const pressure = createGunzip();
  expect(!pressure.write(new Uint8Array(65536)), 'gunzip high water');
  let drained = false;
  pressure.once('drain', () => { drained = true; });
  await Promise.resolve();
  expect(drained, 'gunzip drain after write returns');
  pressure.destroy();
  bytes[bytes.length - 6] ^= 1;
  const failure = await new Promise(resolve => gunzip(wrap(Array.from(bytes)), resolve));
  expect(failure?.code === 'Z_DATA_ERROR', 'callback rejects damaged member');
  await rejects(() => gunzipSync(bytes), 'Z_DATA_ERROR');

  for (const n of [0, 1, 49153, 262144]) {
    const value = randomBytes(n);
    expect(Buffer.isBuffer(value) && value.length === n, 'random buffer');
  }
  const callbacks = [];
  let randomSynchronous = true;
  for (const n of [0, 17]) {
    const returned = randomBytes(n, (error, value) =>
      callbacks.push([randomSynchronous, error === null, Buffer.isBuffer(value), value.length]));
    expect(returned === undefined, 'random callback return');
  }
  randomSynchronous = false;
  await Promise.resolve();
  await Promise.resolve();
  expect(JSON.stringify(callbacks) === '[[false,true,true,0],[false,true,true,17]]', 'random callback order');
  const words = new Uint16Array(6).fill(900);
  const middle = words.subarray(1, 5);
  expect(randomFillSync(middle) === middle && words[0] === 900 && words[5] === 900, 'random window');
  for (const absent of [null, false, 0, '']) {
    const result = randomBytes('007', absent);
    expect(Buffer.isBuffer(result) && result.length === 7, 'decimal random size and absent callback');
  }
  await rejects(() => randomBytes('1048577'), 'RangeError');
  await rejects(() => randomBytes(1048577), 'RangeError');
  await rejects(() => randomFillSync(middle, 3, 2), 'RangeError');

  expect(timingSafeEqual([1, 2], Uint8Array.of(3, 1, 2).subarray(1)), 'byte window');
  expect(!timingSafeEqual([1], [1, 2]), 'size mismatch');
  await rejects(() => timingSafeEqual(new Uint16Array(1), [0, 0]), 'TypeError');
  const key = [0];
  key[Symbol.iterator] = function* () { yield 107; };
  expect(createHmac('sha256', 'k').update('61:'.repeat(90000), 'hex').digest('hex') ===
    '905bbd94201892df7bf39a1935afb610611d19d7ce5b6841c112e6c9e1abf66f', 'separated hex HMAC');
  expect(createHmac('sha256', key).update('abc').digest('hex') ===
    '342e519ce0ad6c03a36b98eeb3f1d130db4813b9df4d1160eda488d712dc78ee', 'iterated key');
}

// Synthetic guest for the local trial profile. Run with and without a visible view.
import strict from 'node:assert/strict';
import { isDeepStrictEqual, stripVTControlCharacters, types } from 'node:util';
import checks from 'util/types';
import guest from 'node:process';
import { EventEmitter } from 'events';
import { finished, Readable, Writable } from 'stream';
import { finished as done, pipeline } from 'node:stream/promises';
import { parse } from 'node:url';

export async function check() {
  strict.equal(checks, types);
  strict.equal(types.isMap(Object.create(Map.prototype)), true);
  strict.equal(types.isPromise({ then() {} }), true);
  strict.equal(types.isBoxedPrimitive(Object(3n)), true);
  strict.equal(stripVTControlCharacters('a\x1b[32mb\x1b[0m'), 'ab');
  strict.equal(isDeepStrictEqual({ x: undefined }, {}), true);
  strict.equal(isDeepStrictEqual({ x: 1, y: 2 }, { y: 2, x: 1 }), false);
  strict.deepEqual({ x: 1, y: 2 }, { y: 2, x: 1 });
  const url = parse('https://example.test/?#f', true);
  strict.equal(url.path, '/?');
  strict.equal('query' in url, false);

  const key = Symbol('fixture');
  const hits = [];
  function receive(value) { 'use strict'; strict.equal(this, undefined); hits.push(value); }
  const before = Date.now() / 1000;
  strict.ok(guest.uptime() >= before && guest.uptime() <= Date.now() / 1000);
  try {
    guest.once(key, receive).on(key, receive);
    strict.equal(guest.listeners(key).length, 1);
    guest.emit(key, 1);
    guest.emit(key, 2);
    strict.deepEqual(hits, [1, 2]);
  } finally {
    guest.removeAllListeners(key);
  }

  const source = new EventEmitter();
  const completions = [];
  finished(source, reason => completions.push(reason));
  const completion = done(source);
  source.emit('close');
  source.emit('error', new Error('late'));
  await completion;
  strict.deepEqual(completions, [null]);
  const output = [];
  await pipeline(Readable.from(['a', 'b']), new Writable({
    objectMode: true,
    write(chunk, encoding, next) { output.push(chunk); next(); }
  }));
  strict.deepEqual(output, ['a', 'b']);
}

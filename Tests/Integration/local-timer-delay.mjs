// Imports and globals share the host scheduler, including delay coercion.
import timers from 'node:timers';
import { setTimeout as sleep } from 'timers/promises';

export async function check() {
  const marker = {};
  const seen = [];
  for (const delay of [NaN, 'not a number', -Infinity, null, undefined, -2.5, 0]) {
    await new Promise(resolve => timers.setTimeout(value => { seen.push(value); resolve(); }, delay, marker));
    if (await sleep(delay, marker) !== marker) throw Error('lost promise payload');
  }
  let reads = 0;
  await new Promise(resolve => {
    const handle = setInterval(value => {
      clearInterval(handle);
      seen.push(value);
      resolve();
    }, { valueOf() { reads++; return NaN; } }, marker);
  });
  if (reads !== 1 || seen.length !== 8 || seen.some(value => value !== marker))
    throw Error('delay conversion or callback arguments');
  const failed = { valueOf() { throw marker; } };
  for (const f of [timers.setTimeout, timers.setInterval]) {
    let error;
    try { f(() => { throw Error('unexpected delivery'); }, failed); } catch (cause) { error = cause; }
    if (error !== marker) throw Error('lost delay error');
  }
  if (await sleep(failed).then(() => false, reason => reason !== marker)) throw Error('lost promise error');
}

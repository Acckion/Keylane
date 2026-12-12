import timers from 'node:timers';
import * as bare from 'timers';

export async function check() {
  for (const name of ['setTimeout', 'setInterval', 'setImmediate', 'clearTimeout', 'clearInterval', 'clearImmediate']) {
    if (typeof timers[name] !== 'function' || timers[name] !== globalThis[name] || bare[name] !== timers[name])
      throw Error('timer binding ' + name);
  }
  let count = 0;
  clearImmediate(bare.setImmediate(() => count++));
  await new Promise(resolve => timers.setImmediate(resolve));
  if (count) throw Error('cancelled callback delivered');
}

if (globalThis.__keylaneViewTimers === true) {
  let blocked = false;
  try { bare.setImmediate(() => {}); } catch { blocked = true; }
  if (!blocked || typeof globalThis.setImmediate !== 'undefined') throw Error('premature activation');
}

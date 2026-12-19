import timers from 'node:timers';
export async function check() {
  for (const name of Object.keys(timers)) {
    if (typeof globalThis[name] !== 'undefined') throw Error('unexpected timer');
    let blocked = false;
    try { timers[name](() => {}) } catch { blocked = true }
    if (!blocked) throw Error('missing grant');
  }
}

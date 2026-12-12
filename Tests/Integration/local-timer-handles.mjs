// Both timer modules and the globals must share one public handle space.
import timers from 'node:timers';
import {setTimeout as sleep} from 'node:timers/promises';

export async function check() {
  const events = [];
  const marker = {};
  let inner;
  const outer = timers.setTimeout(() => events.push('cancelled'), {
    valueOf() {
      inner = setImmediate(value => events.push(value), marker);
      return 1;
    }
  });
  if (inner !== outer + 1) throw Error('nested handle allocation');
  clearImmediate(outer);
  if (await sleep(0, marker) !== marker || events.length !== 1 || events[0] !== marker)
    throw Error('timer cancellation or promise result');

  await new Promise((resolve, reject) => {
    let tick = 0;
    const id = setInterval(function (value) {
      if (++tick === 1) {
        this.args = new Set([marker]);
        return;
      }
      timers.clearTimeout(id);
      if (value !== marker) return reject(Error('interval receiver arguments'));
      if (timers.setImmediate(resolve) !== id + 1) reject(Error('interval consumed public handle'));
    }, 2);
  });
}

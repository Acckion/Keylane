// Empty synthetic snapshot. The local profile exposes the boot snapshot to each new instance.
import { Cache } from '@raycast/api';
export function check() {
  const a = new Cache({ namespace: 'fixture', capacity: 0 });
  const b = new Cache({ namespace: 'fixture' });
  const { set, get, has, remove, subscribe } = a;
  const seen = [];
  subscribe((key, value) => seen.push([key, value]));
  if (set(0, false) !== undefined || !has(0) || get('0') !== 'false') throw Error('conversion');
  if (b.has(0) || !new Cache({ namespace: 'fixture' }).isEmpty) throw Error('snapshot isolation');
  b.set('peer', 42);
  set('next', null);
  set('next', ['a', 'b']);
  if (get(0) !== 'false' || get('next') !== 'a,b' || !remove(0) || has(0) ||
      remove('peer') || b.get('peer') !== '42') throw Error('instance state');
  const expected = [['0','false'],['next','null'],['next','a,b'],['0',undefined]];
  if (JSON.stringify(seen) !== JSON.stringify(expected)) throw Error('notifications');
  let failed = false;
  try { set('invalid', {toString() {throw Error('conversion rejected');}}); } catch { failed = true; }
  if (!failed || seen.length !== 4 || has('invalid')) throw Error('failed conversion published');
}
export function checkDenied() {
  let called = false, denied = false;
  try { new Cache().set({ toString() { called = true; return 'key'; } }, 1); } catch { denied = true; }
  if (called || !denied) throw Error('authorization before coercion');
}

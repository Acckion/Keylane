// Run in the local Tinycast profile with an empty synthetic cache.
import { Cache } from '@raycast/api';

export function check() {
  const first = new Cache({namespace: 'fixture'});
  const peer = new Cache({namespace: 'fixture'});
  const {subscribe, set, remove, clear} = first;
  const events = [];
  const emit = name => (key, value) => events.push([name, key, value]);
  const duplicate = emit('duplicate'), late = emit('late');
  const stopPeer = peer.subscribe(emit('peer'));
  let cancel;
  const stop = subscribe(() => {
    cancel();
    subscribe(late);
    throw Error('listener failed');
  });
  cancel = subscribe(emit('cancelled'));
  const one = subscribe(duplicate), two = subscribe(duplicate);
  set('x','1');
  one();
  remove('x');
  two();
  stop();
  clear({notifySubscribers: false});
  clear();
  peer.set('y','2');
  stopPeer();
  peer.clear();
  const expected = [['duplicate','x','1'],['late','x','1'],['late','x',undefined],
    ['late',undefined,undefined],['peer','y','2']];
  if (JSON.stringify(events) !== JSON.stringify(expected)) throw Error('cache subscription sequence');
}

export function checkDenied() {
  let rejected = false;
  try { new Cache().subscribe(() => {}); } catch { rejected = true; }
  if (!rejected) throw Error('cache grant required');
}

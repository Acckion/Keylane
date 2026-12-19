import '@keylane/reviewed-assets/index.js';
import fs from 'node:fs';
import * as promises from 'node:fs/promises';

// No support grant in View, Menu Bar or No-View. Only run in the isolated helper.
export async function check() {
  const assert = (ok, label) => { if (!ok) throw Error(label) };
  let calls = 0;
  for (const name of ['rm', 'rmdir']) {
    for (const path of ['/support/test', '/support', '/support/../outside', '/assets/item']) {
      const opts = {recursive:true, force:true};
      const label = name + ' ' + path;
      let code;
      try { fs[name+'Sync'](path, opts) } catch (e) { code = e.code }
      assert(code === 'EACCES', label + ' sync');
      let returned = false;
      const result = new Promise(resolve => {
        const value = fs[name](path, opts, (error, data) => {
          calls++;
          resolve(returned && error?.code === 'EACCES' && data === undefined);
        });
        assert(value === undefined, label + ' return');
      });
      returned = true;
      assert(await result, label + ' callback');
      for (const api of [promises, fs.promises]) {
        assert(await api[name](path, opts).then(() => false, e => e.code === 'EACCES'), label + ' promise');
      }
    }
  }
  assert(calls === 8, 'callback count');
}

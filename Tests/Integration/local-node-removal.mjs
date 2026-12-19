// Only run bundled against reviewed assets with an empty synthetic support snapshot.
import '@keylane/reviewed-assets/index.js';
import fs from 'node:fs';
import * as promises from 'node:fs/promises';

export async function check() {
  const path = '/support/missing62';
  const assert = (ok, label) => { if (!ok) throw Error('virtual removal: ' + label); };
  assert(typeof globalThis.keylane?.mutateSupportDirectory === 'function', 'missing virtual support');
  assert(!fs.existsSync(path), 'fixture collision');
  let calls = 0;
  function callback(name, target, options) {
    let sync = true;
    const promise = new Promise((resolve, reject) => {
      fs[name](target, options, (error, value) => {
        calls++;
        if (sync || value !== undefined) reject(Error('callback timing/value'));
        else if (error) reject(error);
        else resolve(value);
      });
    });
    sync = false;
    return promise;
  }
  for (const invoke of [(name,...args) => fs[name+'Sync'](...args), callback,
                        (name,...args) => promises[name](...args)]) {
    for (const name of ['rm','rmdir']) {
      const remove = (target, force) => invoke(name, target, {recursive:true, force});
      for (const force of [false,true]) {
        let error;
        try { await remove(path, force); } catch (e) { error = e; }
        if (force && name === 'rm') assert(!error, 'force');
        else assert(error?.code === 'ENOENT' &&
          error.message === "ENOENT: no such file or directory, unlink '" + path + "'", name + ' diagnostic');
      }
      let denied;
      try { await remove('/support', true); } catch (e) { denied = e; }
      assert(denied?.code === 'EACCES', 'support root');
      fs.mkdirSync(path);
      fs.writeFileSync(path+'/child','x');
      assert(await remove(path, false) === undefined && !fs.existsSync(path), name + ' explicit tree');
    }
  }
  assert(calls === 8, 'callback count');
}

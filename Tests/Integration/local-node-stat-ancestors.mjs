// Synthetic guest with /assets/sample and /support/sample as regular files.
import fs from 'fs';
import nodeFS from 'node:fs';
import promises from 'fs/promises';
import * as nodePromises from 'node:fs/promises';
import { Buffer } from 'node:buffer';
import { URL } from 'node:url';

export async function check(trial = true) {
  let calls = 0, expected = 0;
  function callback(api, name, path, options) {
    expected++;
    let returned = false;
    const done = new Promise((resolve, reject) => {
      api[name](path, options, (error, value) => {
        calls++;
        if (!returned || value !== undefined) reject(Error('callback timing or value'));
        else if (error) reject(error);
        else resolve(value);
      });
    });
    returned = true;
    return done;
  }
  for (const root of ['/assets', '/support']) {
    const file = root + '/sample', path = file + '/child';
    for (const name of ['stat', 'lstat']) {
      if (!fs[name + 'Sync'](file).isFile() || !fs[name + 'Sync'](root).isDirectory())
        throw Error('missing fixture ' + root);
      const variants = [fs, nodeFS].flatMap(api => [
        (p, o) => api[name + 'Sync'](p, o),
        (p, o) => callback(api, name, p, o),
        (p, o) => api.promises[name](p, o)
      ]);
      variants.push((p, o) => promises[name](p, o), (p, o) => nodePromises[name](p, o));
      for (const run of variants) {
        async function probe(input, code) {
          let reads = 0, actual;
          try {
            const result = await run(input, {
              get throwIfNoEntry() {
                if (++reads > 1) throw Error('repeated option access');
                return code !== undefined;
              }
            });
            if (result !== undefined) throw Error('unexpected stats');
          } catch (error) {
            if (!error.code) throw error;
            actual = error.code;
          }
          if (actual !== code) throw Error([name, input, actual, code].join(' '));
        }
        const blocked = trial ? 'ENOTDIR' : 'ENOENT';
        await probe(path, blocked);
        await probe(Buffer.from(path + '/deep/leaf/'), blocked);
        await probe(new URL('file://' + path), blocked);
        await probe(path, undefined);
        await probe(file + '/', 'ENOTDIR');
        await probe(root + '/sample2/child', 'ENOENT');
        await probe(file + '/../child', 'ENOENT');
        await probe(file + '/x'.repeat(512), 'ENOENT');
      }
    }
  }
  if (calls !== expected) throw Error('callback count');
  return true;
}

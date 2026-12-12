// Bundle only in the isolated reviewed-assets View.
import '@keylane/reviewed-assets/index.js';
import fs from 'fs';
import nodeFS from 'node:fs';
import {lstat as promiseStat} from 'fs/promises';
import * as nodePromises from 'node:fs/promises';

function requireTrue(ok, label) { if (!ok) throw Error('links63 ' + label); }
async function common(api, promise, path) {
  function inspect(s) {
    requireTrue(s instanceof api.Stats && s.isSymbolicLink() && !s.isFile() && !s.isDirectory(), path+' type');
    requireTrue(Number.isSafeInteger(s.size) && s.size > 0 && (s.mode & 0o170000) === 0o120000, path+' size/mode');
    for (const field of ['atime','mtime','ctime','birthtime']) {
      requireTrue(s[field] instanceof Date && s[field].getTime() === Math.trunc(s[field+'Ms']), path+' '+field);
    }
  }
  async function callback(p, options) {
    const events = [];
    let failure, result;
    queueMicrotask(()=>events.push('before'));
    api.lstat(p, options, (error,value)=>{events.push('callback'); failure=error; result=value;});
    events.push('sync');
    queueMicrotask(()=>events.push('after'));
    await Promise.resolve();
    requireTrue(events.join() === 'sync,before,callback,after', p+' microtask '+events);
    if (failure) { requireTrue(result === undefined, 'error result'); throw failure; }
    requireTrue(failure === null, 'callback success');
    return result;
  }
  for (const call of [api.lstatSync, callback, api.promises.lstat, promise]) {
    inspect(await call(path));
    const missing='/project/missing63';
    let error;
    try { await call(missing); } catch(e) { error=e; }
    requireTrue(error?.code === 'ENOENT', 'missing '+path);
    requireTrue(await call(missing,{throwIfNoEntry:false}) === undefined, 'suppressed error');
  }
}

export async function check() {
  requireTrue(typeof globalThis.keylane === 'object','isolated View required');
  await Promise.all([[fs,promiseStat],[nodeFS,nodePromises.lstat]].map(async ([api,promise]) => {
    await Promise.all(['/project/live','/project/dangling'].map(async path => {
      await common(api,promise,path);
      for (const miss of [path+'/',path+'/child',path+'/../live','/project/hidden']) {
        requireTrue(api.lstatSync(miss,{throwIfNoEntry:false}) === undefined, 'unexpected link metadata');
      }
      requireTrue(api.existsSync(path) === false,path+' exists');
      for (const op of [api.statSync,api.readFileSync,api.promises.stat,api.promises.readFile]) {
        let error;
        try { await op(path); } catch(e) { error=e; }
        requireTrue(error && !(error instanceof TypeError), path+' accessible '+op.name);
      }
    }));
  }));
}

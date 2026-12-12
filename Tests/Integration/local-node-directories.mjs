// Synthetic No-View /support snapshot only. Pass false for the default profile.
import '@keylane/reviewed-assets/index.js';
import fs from 'node:fs';
import * as promises from 'node:fs/promises';
export async function check(trial=true) {
  let calls=0, expected=0;
  const assert=(ok,label)=>{if(!ok)throw Error(label)};
  const callback=(name,path,options)=>{
    let returned=false;
    expected++;
    const done=new Promise((resolve,reject)=>{
      fs[name](path,options,(error,value)=>{
        calls++;
        if(!returned||value!==undefined)reject(Error('callback timing/value'));
        else if(error)reject(error);
        else resolve(value);
      });
    });
    returned=true;
    return done;
  };
  const path='/support/test', child=path+'/file', recursive={recursive:true};
  for(const call of [(n,...a)=>fs[n+'Sync'](...a),callback,(n,...a)=>promises[n](...a)]) {
    async function probe(name,p,o,code) {
      let error;
      try {assert(await call(name,p,o)===undefined,'bad return')}
      catch(e){if(!e.code)throw e;error=e.code}
      assert(error===code,[name,p,error||'success',code||'success'].join(' '));
    }
    for(const name of ['rm','rmdir']){
      const rm=name==='rm';
      for(const p of ['/support','/assets/item','/support/../item'])
        await probe(name,p,{recursive:true,force:true},'EACCES');
      await probe(name,path,{force:false},'ENOENT');
      await probe(name,path,{force:true},rm?undefined:'ENOENT');
      await probe(name,path,{force:1},rm&&trial?undefined:'ENOENT');
      fs.mkdirSync(path);
      await probe(name,path,{recursive:false},rm&&!trial?'EISDIR':undefined);
      if(rm&&!trial)fs.rmdirSync(path);
      assert(!fs.existsSync(path),'empty remains');
      fs.mkdirSync(path);
      fs.writeFileSync(child,'x');
      await probe(name,path,undefined,rm?'EISDIR':'ENOTEMPTY');
      assert(fs.readFileSync(child,'utf8')==='x','implicit removal');
      for(const recursive of [false,1,'true']) {
        await probe(name,path,{recursive,force:true},rm?'EISDIR':'ENOTEMPTY');
        assert(fs.existsSync(child),'lost child');
      }
      await probe('rmdir',child,recursive,'ENOTDIR');
      assert(fs.readFileSync(child,'utf8')==='x','rmdir removed file');
      await probe(name,path,recursive);
      assert(!fs.existsSync(child)&&!fs.existsSync(path),'tree remains');
    }
    fs.writeFileSync(path,'x');
    await probe('rm',path,{force:false});
    assert(!fs.existsSync(path),'file remains');
  }
  assert(calls===expected&&calls>0,'callback count');
}

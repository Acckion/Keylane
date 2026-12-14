import cp, {exec, execSync, execFile, execFileSync, spawn, spawnSync} from 'child_process';
import {kill} from 'node:process';

export function onEvent() {}
export default async function check() {
  const report = title => {
    if (keylane.toast) keylane.toast(title);
    return globalThis.menuTest ? {markdown:'',actions:[],menu:{visible:true,title,items:[]}} : {markdown:title,actions:[]};
  };
  let phase = 'disabled';
  try {
    if (!keylane.trialProcess) {
      try { execSync('printf wrong'); } catch (e) { if (e.code === 'EACCES') return report('DENIED'); }
      return;
    }
    phase = 'system signal guards';
    for (const id of [0, -1, 1]) {
      try { kill(id, 0); throw Error('unexpected success'); }
      catch (e) { if (e.code !== 'EPERM') throw e; }
    }
    phase = 'shell';
    if (cp.execSync !== execSync || execSync('printf "%s" "$SAMPLE"',{env:{SAMPLE:'中文'}}) !== '中文') throw Error();
    phase = 'direct';
    if (execFileSync('/bin/echo',['$SAMPLE']) !== '$SAMPLE\n') throw Error();
    phase = 'git';
    if (!execFileSync('/usr/bin/git',['--version'],{cwd:'/private/tmp'}).startsWith('git version ')) throw Error();
    phase = 'virtual reference';
    try { execFileSync('sqlite3',['--init','/dev/null','/assets/missing.sqlite','SELECT 1']); throw Error(); }
    catch(e) { if (e.code !== 'EACCES') throw e; }
    phase = 'missing executable';
    try { execFileSync('/nonexistent/keylane-fixture'); throw Error(); }
    catch(e) { if (e.code !== 'ENOENT') throw e; }
    phase = 'nonzero';
    for (const call of [()=>execSync('printf out; printf err >&2; exit 7'),()=>execFileSync('sh',['-c','printf out; printf err >&2; exit 7'])]) {
      try { call(); throw Error(); }
      catch(e) { if (e.status!==7 || e.stdout!=='out' || e.stderr!=='err') throw e; }
    }
    phase = 'execFile callback';
    await new Promise((yes,no)=>execFile('printf',['%s','a b'],(e,s)=>!e && s==='a b'?yes():no(Error())));
    phase = 'exit';
    const r = spawnSync('sh',['-c','printf out; printf err >&2; exit 3']);
    if (r.status !== 3 || r.stdout !== 'out' || r.stderr !== 'err') throw Error();
    phase = 'callback';
    await new Promise((ok,no)=>exec('printf err >&2; exit 4',(e,out,err)=>e?.code===4 && err==='err'?ok():no(Error())));
    phase = 'then';
    if ((await execFile('cat',[],{input:'sample'})).stdout !== 'sample') throw Error();
    phase = 'spawn';
    await new Promise((ok,no)=>{
      const p=spawn('cat');
      let text='';
      p.stdout.on('data',v=>text+=v);
      p.on('error',no);
      p.on('close',code=>code===0 && text==='stdin'?ok():no(Error(text)));
      p.stdin.end('stdin');
    });
    phase = 'stream';
    await new Promise((yes,no)=>{
      const child = spawn('sh',['-c','printf first; sleep 2']);
      child.stdout.on('data',()=>child.kill('SIGKILL'));
      child.on('error',no);
      child.on('close',(_,sig)=>sig==='SIGKILL'?yes():no(Error()));
    });
    phase = 'kill';
    await new Promise((ok,no)=>{
      const p=spawn('sleep',['2']);
      p.on('spawn',()=>{
        if (!kill(p.pid,0) || !kill(p.pid,'SIGSTOP') || !kill(p.pid,'SIGCONT')) throw Error('signal');
        kill(p.pid,'SIGKILL');
      });
      p.on('error',no);
      p.on('close',(code,sig)=>code===null && sig==='SIGKILL'?ok():no(Error()));
    });
    phase = 'timeout';
    try { execFileSync('sleep',['2'],{timeout:25}); throw Error(); }
    catch (e) { if (e.code!=='ETIMEDOUT') throw e; }
    return report('PASS');
  } catch (e) { return report(phase+': '+e.message); }
}

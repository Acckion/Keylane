#if KEYLANE_LOCAL_STORE_TEST
extension MacOSNodeSQLiteExec {
    static let processExports = #"""
const bridge = globalThis.keylane?.trialProcess;
const names = signalNames;
function rpc(request) {
  const reply = JSON.parse(bridge(JSON.stringify(request)) || '{"error":"EIO"}');
  if (reply.error) throw Object.assign(new Error(reply.error), {code:reply.error});
  return reply;
}
function spec(file, args, options, shell) {
  if (!Array.isArray(args)) { options = args ?? options; args = []; }
  const {cwd, env, timeout, input, encoding} = options ?? {};
  if (typeof file !== 'string' || !file) throw new TypeError('Expected command');
  return { op:'start', file:shell ? '/bin/sh' : file, args:shell ? ['-c', file] : args.map(String),
    cwd, env, timeout, encoding, input:input == null ? undefined : Buffer.from(input).toString('base64') };
}
function reader(id, encoding, child) {
  const out = [], err = [];
  let size = 0;
  const decode = parts => {
    const data = Buffer.concat(parts);
    return encoding === null || encoding === 'buffer' ? data : data.toString('utf8');
  };
  return function read() {
    const frame = rpc({op:'read', id});
    for (const [key,parts,stream] of [['out',out,child?.stdout],['err',err,child?.stderr]]) {
      if (!frame[key]) continue;
      const bytes = Buffer.from(frame[key],'base64');
      if ((size += bytes.length) > 256*1024) throw Object.assign(Error('Output limit'), {code:'ENOBUFS'});
      if (stream) stream.push(bytes); else parts.push(bytes);
    }
    if (frame.status === undefined) return null;
    return {stdout:decode(out), stderr:decode(err), status:frame.signal ? null : frame.status,
      signal:frame.signal ? names[frame.signal] ?? frame.signal : null};
  };
}
function failed(result) {
  if (result.status !== 0) return Object.assign(Error('Command failed: ' + result.stderr), result,
    {code:result.status, killed:!!result.signal});
}
function sync(request, spawnMode) {
  const {id} = rpc(request);
  const read = reader(id,request.encoding);
  try {
    let result;
    do { result = read(); } while (!result);
    if (spawnMode) return {...result, pid:0, output:[null,result.stdout,result.stderr]};
    const error = failed(result);
    if (error) throw error;
    return result.stdout;
  } catch (error) {
    try { rpc({op:'kill',id,signal:9}); } catch {}
    throw error;
  }
}
function asyncChild(request, stream, callback) {
  let id, cancelled;
  const child = stream ? new EventEmitter() : {on(){return child;}};
  Object.assign(child, {killed:false,exitCode:null,signalCode:null,stdout:null,stderr:null});
  const chunks = [];
  if (stream) {
    child.stdin = Object.assign(new EventEmitter(), {
      writable:true, write(data){ if (!id) chunks.push(Buffer.from(data)); return true; },
      end(data){ if (data != null) this.write(data); this.writable=false; return this; }, destroy(){}
    });
    child.stdout = new Readable(); child.stderr = new Readable();
    child.stdio = [child.stdin,child.stdout,child.stderr];
    child.ref = child.unref = () => child;
  }
  const release = register(child, signal => {
    if (id) rpc({op:'kill',id,signal:Number(Object.keys(names).find(k=>names[k]===signal))});
    child.killed=true;
    cancelled=signal;
  });
  const promise = Promise.resolve().then(async () => {
    try {
      if (cancelled) return {status:null,signal:cancelled,stdout:'',stderr:''};
      if (chunks.length) request.input = Buffer.concat(chunks).toString('base64');
      id = rpc(request).id;
      if (stream) child.emit('spawn');
      const read = reader(id,request.encoding,child);
      for (;;) {
        const result = read();
        if (result) return result;
        await Promise.resolve();
      }
    } catch (error) {
      if (id) try { rpc({op:'kill',id,signal:9}); } catch {}
      throw error;
    } finally { release(); }
  });
  if (stream) {
    const finish = (status,signal,error) => {
      child.exitCode=status; child.signalCode=signal;
      child.stdout.push(null); child.stderr.push(null);
      if (error) child.emit('error',error); else child.emit('exit',status,signal);
      Promise.resolve().then(()=>child.emit('close',status,signal));
    };
    promise.then(r=>finish(r.status,r.signal),e=>finish(1,null,e));
  } else {
    if (callback) promise.then(r=>callback(failed(r) ?? null,r.stdout,r.stderr),e=>callback(e,'',''));
    child.then=promise.then.bind(promise);
    child.catch=promise.catch.bind(promise);
  }
  return child;
}
function direct(file,...args) {
  const cb = typeof args.at(-1)==='function' ? args.pop() : undefined;
  return asyncChild(spec(file,args[0],args[1],false),false,cb);
}
function shell(command,options,callback) {
  if (typeof options==='function') { callback=options; options=undefined; }
  return asyncChild(spec(command,[],options,true),false,callback);
}
// Keep virtual database references inside the selected-file / asset broker.
function route(host, virtual, command) {
  const call = (...args) => {
    if (command && globalThis.keylane?.applicationPaths && /^open -a /.test(args[0])) return virtual(...args);
    const useVirtual = command ? /^sqlite3 +--init +.*\/(assets|selection)\//.test(args[0]) :
      args[0]==='sqlite3' && /^\/(assets|selection)\//.test(args[1]?.[2]);
    return (useVirtual ? virtual : host)(...args);
  };
  if (virtual[custom]) call[custom] = (...args) => {
    const child = call(...args);
    const result = child.then(r=>{
      const error = failed(r);
      if (error) throw error;
      return {stdout:r.stdout,stderr:r.stderr};
    });
    result.child = child;
    return result;
  };
  return call;
}
const api = Object.freeze(bridge ? {
  exec:route(shell,exec,true), execFile:route(direct,execFile),
  execSync:route((cmd,opts)=>sync(spec(cmd,[],opts,true),false),execSync,true),
  execFileSync:route((file,args,opts)=>sync(spec(file,args,opts,false),false),execFileSync),
  spawn:route((file,args,opts)=>asyncChild(spec(file,args,opts,!!(Array.isArray(args)?opts:args)?.shell),true),spawn),
  spawnSync:route((file,args,opts)=>sync(spec(file,args,opts,false),true),spawnSync),
} : {exec,execSync,execFile,execFileSync,spawn,spawnSync});
const {exec:runShell, execSync:runShellSync, execFile:runFile, execFileSync:runFileSync,
       spawn:startChild, spawnSync:startChildSync} = api;
export {runShell as exec, runShellSync as execSync, runFile as execFile,
        runFileSync as execFileSync, startChild as spawn, startChildSync as spawnSync};
export default api;
"""#
}
#endif

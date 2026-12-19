import JavaScriptCore

// Bounded default-reader subset. Review remaining compatibility limits before wiring.
func installRuntimeReadableStream(in context: JSContext) -> JSValue? {
    context.evaluateScript(#"""
// Independent bounded default-reader subset; no host capabilities.
(() => {
 if (typeof globalThis.ReadableStream !== 'undefined') return;
 const streams = new WeakMap(), readers = new WeakMap(), controllers = new WeakMap();
 const MAX_ITEMS = 1024, MAX_BYTES = 256 * 1024;
 function deferred() { let yes, no; const d={settled:false}; d.promise=new Promise((a,b)=>{yes=v=>{if(!d.settled){d.settled=true;a(v)}};no=e=>{if(!d.settled){d.settled=true;b(e)}}}); d.resolve=yes; d.reject=no; d.promise.catch(()=>{}); return d; }
 function rejected(e) { const d=deferred();d.reject(e);return d; }
 function streamOf(x) { const s=streams.get(x);if(!s)throw new TypeError('Invalid ReadableStream');return s; }
 function readerOf(x) { const r=readers.get(x);if(!r||!r.stream)throw new TypeError('Reader has no stream');return r; }
 function cost(x) { if(typeof x==='string')return x.length*2;if(ArrayBuffer.isView(x))return x.buffer.byteLength;if(x instanceof ArrayBuffer)return x.byteLength;return 0; }
 function finish(s) { if(s.state!=='readable')return;s.state='closed';for(const r of s.requests.splice(0))r.resolve({value:undefined,done:true});if(s.reader)s.reader.closed.resolve(); }
 function fail(s,e) { if(s.state!=='readable')return;s.state='errored';s.error=e;s.queue.length=0;s.bytes=0;s.total=0;for(const r of s.requests.splice(0))r.reject(e);if(s.reader)s.reader.closed.reject(e); }
 function shouldPull(s) { return s.started&&s.state==='readable'&&!s.closeRequested&&typeof s.source.pull==='function'&&(s.requests.length>0||s.hwm-s.total>0); }
 function pull(s) { if(!shouldPull(s))return;if(s.pulling){s.again=true;return;}s.pulling=true;Promise.resolve().then(()=>s.source.pull(s.controller)).then(()=>{s.pulling=false;if(s.again){s.again=false;pull(s);}},e=>{s.pulling=false;fail(s,e);}); }
 class Controller {
  get desiredSize() {const s=controllers.get(this);if(!s)throw new TypeError('Invalid controller');return s.state==='errored'?null:s.state==='closed'?0:s.hwm-s.total;}
  enqueue(value) {const s=controllers.get(this);if(!s)throw new TypeError('Invalid controller');if(s.state!=='readable'||s.closeRequested)throw new TypeError('Stream cannot enqueue');if(s.requests.length){s.requests.shift().resolve({value,done:false});pull(s);return;}let size,bytes;try{size=s.size?Number(s.size(value)):1;bytes=cost(value);if(!Number.isFinite(size)||size<0)throw new RangeError('Invalid chunk size');}catch(e){fail(s,e);throw e;}if(s.state!=='readable'||s.closeRequested)throw new TypeError('Stream cannot enqueue');if(s.queue.length>=MAX_ITEMS||bytes>MAX_BYTES-s.bytes){const e=new RangeError('ReadableStream retention limit exceeded');fail(s,e);throw e;}s.queue.push({value,size,bytes});s.total+=size;s.bytes+=bytes;pull(s);}
  close(){const s=controllers.get(this);if(!s)throw new TypeError('Invalid controller');if(s.state!=='readable'||s.closeRequested)throw new TypeError('Stream cannot close');s.closeRequested=true;if(!s.queue.length)finish(s);}
  error(e){const s=controllers.get(this);if(!s)throw new TypeError('Invalid controller');fail(s,e);}
 }
 function cancel(s,reason){s.disturbed=true;if(s.state==='closed')return Promise.resolve();if(s.state==='errored')return Promise.reject(s.error);s.queue.length=0;s.bytes=0;s.total=0;finish(s);try{return Promise.resolve(s.source.cancel?.(reason)).then(()=>undefined);}catch(e){return Promise.reject(e);}}
 class Reader {
  constructor(stream){const s=streamOf(stream);if(s.reader)throw new TypeError('Stream is locked');const r={stream,s,closed:deferred()};readers.set(this,r);s.reader=r;if(s.state==='closed')r.closed.resolve();else if(s.state==='errored')r.closed.reject(s.error);}
  get closed(){const r=readers.get(this);return r?r.closed.promise:Promise.reject(new TypeError('Invalid reader'));}
  read(){let s;try{s=readerOf(this).s;}catch(e){return Promise.reject(e);}s.disturbed=true;if(s.queue.length){const item=s.queue.shift();s.total-=item.size;s.bytes-=item.bytes;if(s.closeRequested&&!s.queue.length)finish(s);else pull(s);return Promise.resolve({value:item.value,done:false});}if(s.state==='closed')return Promise.resolve({value:undefined,done:true});if(s.state==='errored')return Promise.reject(s.error);if(s.requests.length>=MAX_ITEMS)return Promise.reject(new RangeError('ReadableStream pending read limit exceeded'));const r=deferred();s.requests.push(r);pull(s);return r.promise;}
  cancel(reason){try{return cancel(readerOf(this).s,reason);}catch(e){return Promise.reject(e);}}
  releaseLock(){const r=readers.get(this);if(!r)throw new TypeError('Invalid reader');if(!r.stream)return;const e=new TypeError('Reader has been released');for(const q of r.s.requests.splice(0))q.reject(e);if(r.closed.settled)r.closed=rejected(e);else r.closed.reject(e);r.s.reader=null;r.s=null;r.stream=null;}
 }
 async function pipe(readable,destination,options){
  const reader=readable.getReader();let writer;
  try{writer=destination.getWriter();}catch(e){reader.releaseLock();throw e;}
  const signal=options.signal; let abortHandler, interrupt, interrupted;
  function trigger(event){if(interrupted)return;interrupted=event;if(interrupt)interrupt(event);}
  if(signal){abortHandler=()=>{if(signal.aborted)trigger({aborted:true,error:signal.reason});};if(signal.aborted)abortHandler();else signal.addEventListener('abort',abortHandler);}
  writer.closed.then(()=>trigger({destination:true,error:new TypeError('Destination closed prematurely')}),error=>trigger({destination:true,error}));
  function wait(operation){return new Promise(resolve=>{let settled=false;const done=value=>{if(settled)return;settled=true;if(interrupt===done)interrupt=null;resolve(value);};if(interrupted){operation.catch(()=>{});done(interrupted);return;}interrupt=done;operation.then(done,error=>done({destination:true,error}));});}
  async function cancelSource(e){if(!options.preventCancel)await reader.cancel(e);}
  async function abortDestination(e){if(!options.preventAbort)await writer.abort(e);}
  try{
   while(true){
    let ready;try{ready=await wait(writer.ready.then(()=>({ready:true})));}catch(e){await cancelSource(e);throw e;}
    if(ready.aborted){await Promise.all([abortDestination(ready.error),cancelSource(ready.error)]);throw ready.error;}
    if(ready.destination){await cancelSource(ready.error);throw ready.error;}
    const item=await wait(reader.read().then(value=>({value}),error=>({source:true,error})));
    if(item.aborted){await Promise.all([abortDestination(item.error),cancelSource(item.error)]);throw item.error;}
    if(item.destination){await cancelSource(item.error);throw item.error;}
    if(item.source){await abortDestination(item.error);throw item.error;}
    if(item.value.done){if(!options.preventClose)await writer.close();return;}
    const written=await wait(writer.write(item.value.value).then(()=>({written:true}),error=>({destination:true,error})));
    if(written.aborted){await Promise.all([abortDestination(written.error),cancelSource(written.error)]);throw written.error;}
    if(written.destination){await cancelSource(written.error);throw written.error;}
   }
  }finally{if(signal&&abortHandler)signal.removeEventListener('abort',abortHandler);reader.releaseLock();writer.releaseLock();}
 }
 function optionsFor(x){if(x===undefined)return {};if(x===null||typeof x!=='object')throw new TypeError('Invalid pipe options');if(x.signal!==undefined&&(!x.signal||typeof x.signal.aborted!=='boolean'||typeof x.signal.addEventListener!=='function'||typeof x.signal.removeEventListener!=='function'))throw new TypeError('Invalid AbortSignal');return x;}
 globalThis.ReadableStream=class ReadableStream {
  constructor(source={},strategy={}){if(!source||typeof source!=='object'||!strategy||typeof strategy!=='object')throw new TypeError('Invalid stream options');if(source.type!==undefined)throw new RangeError('Byte streams are unsupported');if(strategy.size!==undefined&&typeof strategy.size!=='function')throw new TypeError('size must be a function');const hwm=strategy.highWaterMark===undefined?1:Number(strategy.highWaterMark);if(!Number.isFinite(hwm)||hwm<0||hwm>MAX_ITEMS)throw new RangeError('Invalid highWaterMark');const s={source,size:strategy.size,hwm,state:'readable',queue:[],requests:[],total:0,bytes:0,reader:null,started:false,pulling:false,again:false,closeRequested:false,disturbed:false};s.controller=new Controller();controllers.set(s.controller,s);streams.set(this,s);const started=source.start?.(s.controller);Promise.resolve(started).then(()=>{s.started=true;pull(s);},e=>fail(s,e));}
  get locked(){return !!streamOf(this).reader;}
  getReader(options={}){if(!options||typeof options!=='object')throw new TypeError('Invalid reader options');if(options.mode!==undefined)throw new RangeError('BYOB readers are unsupported');return new Reader(this);}
  cancel(reason){const s=streamOf(this);return s.reader?Promise.reject(new TypeError('Stream is locked')):cancel(s,reason);}
  pipeTo(destination,options){try{return pipe(this,destination,optionsFor(options));}catch(e){return Promise.reject(e);}}
  pipeThrough(transform,options){if(!transform||!transform.readable||!transform.writable)throw new TypeError('Invalid transform');const o=optionsFor(options);if(this.locked||transform.writable.locked)throw new TypeError('Stream is locked');pipe(this,transform.writable,o).catch(()=>{});return transform.readable;}
  [Symbol.asyncIterator](){
   const reader=this.getReader();let done=false, pending=0, chain=Promise.resolve();
   const enqueue=fn=>{if(pending>=MAX_ITEMS)return Promise.reject(new RangeError('Iterator request limit exceeded'));pending++;const p=chain.then(fn);chain=p.then(()=>{pending--;},()=>{pending--;});return p;};
   return { [Symbol.asyncIterator](){return this;},
    next(){return enqueue(async()=>{if(done)return {value:undefined,done:true};try{const x=await reader.read();if(x.done){done=true;reader.releaseLock();}return x;}catch(e){done=true;reader.releaseLock();throw e;}});},
    return(value){return enqueue(async()=>{if(!done){done=true;try{await reader.cancel(value);}finally{reader.releaseLock();}}return {value,done:true};});}
   };
  }
 };
 return stream => streamOf(stream).disturbed;
})();

"""#)
}

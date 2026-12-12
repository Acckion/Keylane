import JavaScriptCore

/// Bounded synthetic Response; no networking.
func installRuntimeWebResponse(in context: JSContext, isDisturbed: JSValue, blobBytes: JSValue, encodeForm: JSValue) {
    context.evaluateScript(#"""
// Independently implemented bounded in-memory Response; no network capability.
((isDisturbed, blobBytes, encodeForm) => {
 if(typeof globalThis.Response!=='undefined')return;
 const states=new WeakMap(), MAX=1024*1024;
 function state(x){const s=states.get(x);if(!s)throw new TypeError('Invalid Response');return s;}
 function copyBytes(x){
  let bytes;
  if(x instanceof ArrayBuffer)bytes=new Uint8Array(x);
  else if(ArrayBuffer.isView(x))bytes=new Uint8Array(x.buffer,x.byteOffset,x.byteLength);
  else throw new TypeError('Response stream chunks must be bytes');
  if(bytes.byteLength>MAX)throw new RangeError('Response body limit exceeded');return bytes.slice();
 }
 function bodyStream(bytes){let offset=0;return new ReadableStream({pull(c){if(offset===bytes.length){c.close();return;}const end=Math.min(offset+64*1024,bytes.length);c.enqueue(bytes.slice(offset,end));offset=end;}});}
 function split(source){
  const reader=source.getReader();let reading=null,done=false,total=0,count=0;const branches=[{active:true},{active:true}];
  async function pump(){
   if(done)return;if(reading)return reading;
   reading=(async()=>{try{const item=await reader.read();if(item.done){done=true;for(const b of branches)if(b.active)b.controller.close();reader.releaseLock();return;}
    const bytes=copyBytes(item.value);total+=bytes.length;if(++count>1024||total>MAX)throw new RangeError('Response body limit exceeded');
    for(const b of branches)if(b.active)b.controller.enqueue(bytes.slice());
   }catch(e){done=true;for(const b of branches)if(b.active)b.controller.error(e);try{await reader.cancel(e)}catch(_){}reader.releaseLock();}finally{reading=null;}})();return reading;
  }
  return branches.map(b=>new ReadableStream({start(c){b.controller=c},pull(){return pump()},cancel(reason){b.active=false;if(!branches.some(x=>x.active)&&!done){done=true;return reader.cancel(reason).finally(()=>reader.releaseLock());}}},{highWaterMark:0}));
 }
 async function consume(response){
  const s=state(response);if(!s.body)return new Uint8Array(0);if(isDisturbed(s.body)||s.body.locked)throw new TypeError('Response body is unusable');
  const reader=s.body.getReader(), pieces=[];let total=0,count=0;
  try{while(true){const item=await reader.read();if(item.done)break;const chunk=copyBytes(item.value);total+=chunk.length;if(++count>1024||total>MAX)throw new RangeError('Response body limit exceeded');pieces.push(chunk);}}
  catch(e){try{await reader.cancel(e)}catch(_){}throw e;}finally{reader.releaseLock();}
  const out=new Uint8Array(total);let offset=0;for(const p of pieces){out.set(p,offset);offset+=p.length;}return out;
 }
 globalThis.Response=class Response {
  constructor(body=null,init={},url=''){
   if(init===null||typeof init!=='object')throw new TypeError('Invalid Response init');
   const status=init.status===undefined?200:Number(init.status);
   if(!Number.isInteger(status)||status<200||status>599)throw new RangeError('Invalid response status');
   const text=init.statusText===undefined?'':String(init.statusText);if(/[^\t\x20-\x7e\x80-\xff]/.test(text))throw new TypeError('Invalid status text');
   if(body!==null&&body!==undefined&&[204,205,304].includes(status))throw new TypeError('Status cannot have a body');
   const headers=new Headers(init.headers);let stream=null, snapshot=null;
   if(body!==null&&body!==undefined){
    if(body instanceof ReadableStream){if(body.locked||isDisturbed(body))throw new TypeError('Stream is unusable');stream=body;}
    else {let bytes;const encoded=encodeForm(body);if(encoded!==null){bytes=encoded.bytes;if(!headers.has('content-type'))headers.set('content-type',encoded.type);}else if(typeof body==='string'){if(body.length>MAX)throw new RangeError('Response body limit exceeded');bytes=new TextEncoder().encode(body);if(!headers.has('content-type'))headers.set('content-type','text/plain;charset=UTF-8');}else {bytes=blobBytes(body);if(bytes===null)bytes=copyBytes(body);else if(body.type&&!headers.has('content-type'))headers.set('content-type',body.type);}if(bytes.length>MAX)throw new RangeError('Response body limit exceeded');snapshot=bytes;stream=bodyStream(snapshot);}
   }
   const s={status,text,headers,body:stream,snapshot,url:String(url)};states.set(this,s);
  }
  get status(){return state(this).status}get statusText(){return state(this).text}get headers(){return state(this).headers}get ok(){const n=state(this).status;return n>=200&&n<300}get type(){return 'default'}get url(){return state(this).url}get redirected(){return false}get body(){return state(this).body}get bodyUsed(){const b=state(this).body;return b?isDisturbed(b):false}
  async bytes(){return consume(this)}
  async arrayBuffer(){const b=await consume(this);return b.buffer}
  async text(){return new TextDecoder().decode(await consume(this))}
  async json(){return JSON.parse(await this.text())}
  async blob(){const s=state(this);return new Blob([await consume(this)],{type:s.headers.get('content-type')??''})}
  clone(){const s=state(this);if(s.body&&(isDisturbed(s.body)||s.body.locked))throw new TypeError('Response body is unusable');const result=new Response(s.snapshot===null?null:s.snapshot,{status:s.status,statusText:s.text,headers:s.headers},s.url);if(s.body&&s.snapshot===null){const pair=split(s.body);s.body=pair[0];const r=state(result);r.body=pair[1];}return result;}
 };
});

"""#)?.call(withArguments: [isDisturbed, blobBytes, encodeForm])
}

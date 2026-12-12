import JavaScriptCore

/// Bounded in-memory blob snapshots, without filesystem or host access.
/// The returned private closure copies bytes for other BodyInit installers.
func installRuntimeWebBlob(in context: JSContext) -> JSValue? {
    context.evaluateScript(#"""
(() => {
 if (typeof globalThis.Blob !== 'undefined' || typeof globalThis.File !== 'undefined') return null;
 const states=new WeakMap(), files=new WeakMap(), max=256*1024, maxParts=1024;
 function state(blob){const s=states.get(blob);if(!s)throw new TypeError('Invalid Blob');return s}
 function string(value){if(typeof value==='symbol')throw new TypeError('Cannot convert Symbol');return String(value)}
 function typeOf(value){const s=string(value);return /^[\x20-\x7e]*$/.test(s)?s.toLowerCase():''}
 function index(value,size){let n=Number(value);if(Number.isNaN(n))n=0;if(n===Infinity)return size;if(n===-Infinity)return 0;n=Math.trunc(n);return n<0?Math.max(size+n,0):Math.min(n,size)}
 function bytesOf(value){
  if(states.has(value))return state(value).data;
  if(value instanceof ArrayBuffer)return new Uint8Array(value);
  if(ArrayBuffer.isView(value))return new Uint8Array(value.buffer,value.byteOffset,value.byteLength);
  const text=string(value);if(text.length>max)throw new RangeError('Blob size limit exceeded');return new TextEncoder().encode(text);
 }
 class Blob {
  constructor(parts=[],options={}){
   if(parts==null||typeof parts[Symbol.iterator]!=='function')throw new TypeError('Blob parts must be iterable');
   if(options==null)options={};if(options.endings!==undefined&&!['transparent','native'].includes(options.endings))throw new TypeError('Invalid endings');
   let count=0,size=0;const chunks=[];
   for(const part of parts){if(++count>maxParts)throw new RangeError('Blob part limit exceeded');const b=bytesOf(part);if(b.byteLength>max-size)throw new RangeError('Blob size limit exceeded');const copy=b.slice();chunks.push(copy);size+=copy.length}
   const data=new Uint8Array(size);let pos=0;for(const b of chunks){data.set(b,pos);pos+=b.length}
   states.set(this,{data,type:typeOf(options.type??'')});
  }
  get size(){return state(this).data.length} get type(){return state(this).type}
  async arrayBuffer(){return state(this).data.slice().buffer} async bytes(){return state(this).data.slice()} async text(){return new TextDecoder().decode(state(this).data)}
  slice(start=0,end=this.size,contentType=''){const s=state(this),a=index(start,s.data.length),b=index(end,s.data.length);return new Blob([s.data.subarray(a,Math.max(a,b))],{type:contentType})}
  stream(){const data=state(this).data;let pos=0;return new ReadableStream({pull(c){if(pos>=data.length){c.close();return}const end=Math.min(pos+65536,data.length);c.enqueue(data.slice(pos,end));pos=end;if(pos===data.length)c.close()}})}
 }
 class File extends Blob {
  constructor(parts,name,options={}){if(arguments.length<2)throw new TypeError('File requires parts and name');super(parts,options);let last=options?.lastModified===undefined?Date.now():Number(options.lastModified);if(!Number.isFinite(last))last=0;const raw=string(name);if(raw.length>max)throw new RangeError('File name limit exceeded');files.set(this,{name:new TextDecoder('utf-8',{ignoreBOM:true}).decode(new TextEncoder().encode(raw)),lastModified:Math.trunc(last)})}
  get name(){const s=files.get(this);if(!s)throw new TypeError('Invalid File');return s.name}get lastModified(){const s=files.get(this);if(!s)throw new TypeError('Invalid File');return s.lastModified}
 }
 globalThis.Blob=Blob;globalThis.File=File;
 return value=>states.has(value)?state(value).data.slice():null;
})()
"""#)
}

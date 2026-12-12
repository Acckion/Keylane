import JavaScriptCore

/// Host-free, bounded Headers and Request objects. No network operations.
func installRuntimeWebRequest(in context: JSContext, blobBytes: JSValue, encodeForm: JSValue) {
    context.evaluateScript(#"""
((blobBytes, encodeForm) => {
 const max=256*1024, maxHeaders=1024;
 const str=v=>{if(typeof v==='symbol')throw new TypeError('Cannot convert Symbol');return String(v)};
 const token=/^[!#$%&'*+.^_`|~0-9A-Za-z-]+$/;
 function nameOf(v){const s=str(v);if(!token.test(s))throw new TypeError('Invalid header name');if(s.length>max)throw new RangeError('Header name limit exceeded');return s.toLowerCase()}
 function valueOf(v){const s=str(v).replace(/^[\t ]+|[\t ]+$/g,'');if(/[^\t\x20-\x7e\x80-\xff]/.test(s))throw new TypeError('Invalid header value');if(s.length>max)throw new RangeError('Header value limit exceeded');return s}
 const headers=new WeakMap();
 function hm(v){const m=headers.get(v);if(!m)throw new TypeError('Invalid Headers');return m}
 function put(m,k,v){let size=k.length+v.length;for(const [name,value] of m)if(name!==k)size+=name.length+value.length;if(size>max)throw new RangeError('Headers limit exceeded');m.set(k,v)}
 if(typeof globalThis.Headers==='undefined')globalThis.Headers=class Headers{
  constructor(init){headers.set(this,new Map());if(init==null)return;if(typeof init[Symbol.iterator]==='function'){let count=0;for(const pair of init){if(++count>maxHeaders)throw new RangeError('Header limit exceeded');if(pair==null||typeof pair[Symbol.iterator]!=='function')throw new TypeError('Invalid header pair');const it=pair[Symbol.iterator](),a=it.next(),b=it.next(),end=it.next();if(a.done||b.done||!end.done)throw new TypeError('Invalid header pair');this.append(a.value,b.value)}}else if(typeof init==='object'){for(const k of Object.keys(init))this.append(k,init[k])}else throw new TypeError('Invalid headers')}
  append(name,value){if(arguments.length<2)throw new TypeError('Missing header value');const k=nameOf(name),v=valueOf(value),m=hm(this),old=m.get(k);if(old===undefined&&m.size>=maxHeaders)throw new RangeError('Header limit exceeded');const next=old===undefined?v:old+', '+v;if(next.length>max)throw new RangeError('Header value limit exceeded');put(m,k,next)}
  set(name,value){if(arguments.length<2)throw new TypeError('Missing header value');const k=nameOf(name),v=valueOf(value),m=hm(this);if(!m.has(k)&&m.size>=maxHeaders)throw new RangeError('Header limit exceeded');put(m,k,v)}
  get(name){if(!arguments.length)throw new TypeError('Missing header name');return hm(this).get(nameOf(name))??null}
  has(name){if(!arguments.length)throw new TypeError('Missing header name');return hm(this).has(nameOf(name))}
  delete(name){if(!arguments.length)throw new TypeError('Missing header name');hm(this).delete(nameOf(name))}
  *entries(){const m=hm(this);for(const k of [...m.keys()].sort())yield [k,m.get(k)]}
  *keys(){for(const [k] of this.entries())yield k}
  *values(){for(const [,v] of this.entries())yield v}
  [Symbol.iterator](){return this.entries()}
  forEach(fn,thisArg){if(typeof fn!=='function')throw new TypeError('Invalid callback');for(const [k,v] of this.entries())fn.call(thisArg,v,k,this)}
  toJSON(){return Object.fromEntries(this.entries())}
 };
 const requests=new WeakMap();
 function rs(v){const s=requests.get(v);if(!s)throw new TypeError('Invalid Request');return s}
 function payload(body){if(body==null)return null;let bytes;if(typeof body==='string'){if(body.length>max)throw new RangeError('Request body limit exceeded');bytes=new TextEncoder().encode(body);}else if(body instanceof ArrayBuffer)bytes=new Uint8Array(body);else if(ArrayBuffer.isView(body))bytes=new Uint8Array(body.buffer,body.byteOffset,body.byteLength);else {bytes=blobBytes(body);if(bytes===null)throw new TypeError('Unsupported Request body');}if(bytes.byteLength>max)throw new RangeError('Request body limit exceeded');return bytes.slice()}
 function urlOf(input){let url=str(input);if(typeof URL==='function'){const parsed=new URL(url);if(parsed.username||parsed.password)throw new TypeError('URL credentials are not allowed');parsed.hash='';return parsed.href}if(url.length>max||!/^[A-Za-z][A-Za-z0-9+.-]*:\/\/[^/?#@]+/.test(url)||/^[A-Za-z][A-Za-z0-9+.-]*:\/\/[^/?#]*@/.test(url)||/[\s]/.test(url))throw new TypeError('Invalid URL');return url.split('#')[0]}
 function read(s){if(s.used||s.stream?.locked)return Promise.reject(new TypeError('Body already used'));s.used=!!s.bytes;if(s.bytes&&s.stream){const reader=s.stream.getReader();return reader.read().then(()=>s.bytes.slice()).finally(()=>reader.releaseLock())}return Promise.resolve(s.bytes?s.bytes.slice():new Uint8Array())}
 if(typeof globalThis.Request==='undefined')globalThis.Request=class Request{
  constructor(input,init={}){
   if(!arguments.length)throw new TypeError('Missing request input');if(init==null||typeof init!=='object')throw new TypeError('Invalid request options');const old=input instanceof Request?rs(input):null;
   if(old&&(old.used||old.stream?.locked))throw new TypeError('Body already used');
   const url=old?old.url:urlOf(input), raw=init.method===undefined?(old?old.method:'GET'):str(init.method);
   if(!token.test(raw)||/^(CONNECT|TRACE|TRACK)$/i.test(raw))throw new TypeError('Invalid request method');const method=/^(DELETE|GET|HEAD|OPTIONS|POST|PUT)$/i.test(raw)?raw.toUpperCase():raw;
   const hdr=new Headers(init.headers===undefined?(old?old.headers:undefined):init.headers);
   const chosen=init.body!==undefined?init.body:(old?old.bytes:null), encoded=encodeForm(chosen), bytes=payload(encoded===null?chosen:encoded.bytes);if(bytes&&(method==='GET'||method==='HEAD'))throw new TypeError('GET or HEAD cannot have a body');
   if(!hdr.has('content-type')){if(encoded!==null)hdr.set('content-type',encoded.type);else if(typeof chosen==='string')hdr.set('content-type','text/plain;charset=UTF-8');else if(chosen instanceof Blob&&chosen.type)hdr.set('content-type',chosen.type);}
   const parent=init.signal===undefined?(old?old.signal:null):init.signal;if(parent!=null&&!(parent instanceof AbortSignal))throw new TypeError('Invalid signal');
   const signal=parent==null?new AbortController().signal:AbortSignal.any([parent]);
   requests.set(this,{url,method,headers:hdr,bytes,stream:null,used:false,signal});
  }
  get url(){return rs(this).url}get method(){return rs(this).method}get headers(){return rs(this).headers}get signal(){return rs(this).signal}get bodyUsed(){return rs(this).used}
  get body(){const s=rs(this);if(!s.bytes)return null;if(!s.stream)s.stream=new ReadableStream({start(c){if(s.used)c.close()},pull(c){s.used=true;c.enqueue(s.bytes.slice());c.close()},cancel(){s.used=true}},{highWaterMark:0});return s.stream}
  clone(){const s=rs(this);if(s.used||s.stream?.locked)throw new TypeError('Body already used');return new Request(this)}
  async bytes(){return read(rs(this))}async arrayBuffer(){return (await read(rs(this))).buffer}async text(){return new TextDecoder().decode(await read(rs(this)))}async json(){return JSON.parse(await this.text())}
 };
});
"""#)?.call(withArguments: [blobBytes, encodeForm])
}

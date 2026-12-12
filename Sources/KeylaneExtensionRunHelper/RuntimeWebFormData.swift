import JavaScriptCore

/// Synthetic, bounded FormData and shared BodyInit serialization; no network.
func installRuntimeWebFormData(in context: JSContext, blobBytes: JSValue) -> JSValue? {
    context.evaluateScript(#"""
(blobBytes => {
 const forms=new WeakMap(), max=256*1024, maxEntries=1024;
 let serial=0;
 function str(x){if(typeof x==='symbol')throw new TypeError('Cannot convert Symbol');return String(x)}
 function usv(x){const s=str(x);if(s.length>max)throw new RangeError('Form value limit exceeded');return new TextDecoder('utf-8',{ignoreBOM:true}).decode(new TextEncoder().encode(s))}
 function list(x){const a=forms.get(x);if(!a)throw new TypeError('Invalid FormData');return a}
 function valueOf(v,filename,explicit){
  const bytes=blobBytes(v);
  if(bytes!==null){const name=explicit?usv(filename):(v instanceof File?v.name:'blob');return v instanceof File&&!explicit?v:new File([v],name,{type:v.type});}
  if(explicit)throw new TypeError('Filename requires Blob');return usv(v);
 }
 function check(a){if(a.length>maxEntries)throw new RangeError('Form entry limit exceeded');let total=0;for(const [k,v] of a){total+=k.length*2+(typeof v==='string'?v.length*2:v.size+v.name.length*2);if(total>max)throw new RangeError('Form data limit exceeded')}}
 if(typeof globalThis.FormData==='undefined')globalThis.FormData=class FormData{
  constructor(){forms.set(this,[])}
  append(name,value,filename){if(arguments.length<2)throw new TypeError('Missing arguments');const a=list(this), item=[usv(name),valueOf(value,filename,arguments.length>2)],next=[...a,item];check(next);a.push(item)}
  set(name,value,filename){if(arguments.length<2)throw new TypeError('Missing arguments');const a=list(this),k=usv(name),item=[k,valueOf(value,filename,arguments.length>2)],at=a.findIndex(x=>x[0]===k),next=a.filter(x=>x[0]!==k);next.splice(at<0?next.length:at,0,item);check(next);forms.set(this,next)}
  delete(name){if(!arguments.length)throw new TypeError('Missing name');const k=usv(name);forms.set(this,list(this).filter(x=>x[0]!==k))}
  get(name){if(!arguments.length)throw new TypeError('Missing name');const k=usv(name);return list(this).find(x=>x[0]===k)?.[1]??null}
  getAll(name){if(!arguments.length)throw new TypeError('Missing name');const k=usv(name);return list(this).filter(x=>x[0]===k).map(x=>x[1])}
  has(name){if(!arguments.length)throw new TypeError('Missing name');const k=usv(name);return list(this).some(x=>x[0]===k)}
  *entries(){for(let i=0;i<list(this).length;i++){const e=list(this)[i];yield [e[0],e[1]]}}*keys(){for(const [k] of this.entries())yield k}*values(){for(const [,v] of this.entries())yield v}[Symbol.iterator](){return this.entries()}
  forEach(fn,thisArg){if(typeof fn!=='function')throw new TypeError('Invalid callback');for(const [k,v] of this.entries())fn.call(thisArg,v,k,this)}
 };
 const encoder=new TextEncoder();
 const crlf=s=>s.replace(/\r\n|\r|\n/g,'\r\n');
 const quote=s=>crlf(s).replace(/\r/g,'%0D').replace(/\n/g,'%0A').replace(/"/g,'%22');
 function contains(data,needle){outer:for(let i=0;i<=data.length-needle.length;i++){for(let j=0;j<needle.length;j++)if(data[i+j]!==needle[j])continue outer;return true}return false}
 function serialize(body){
  if(typeof URLSearchParams!=='undefined'&&body instanceof URLSearchParams){const text=body.toString();if(text.length>max)throw new RangeError('Body limit exceeded');const bytes=encoder.encode(text);if(bytes.length>max)throw new RangeError('Body limit exceeded');return {bytes,type:'application/x-www-form-urlencoded;charset=UTF-8'}}
  if(!forms.has(body))return null;
  const entries=list(body).map(([name,value])=>[name,value,typeof value==='string'?encoder.encode(crlf(value)):blobBytes(value)]);
  let boundary,marker,attempts=0;do{if(++attempts>32||++serial>1000000)throw new RangeError('Boundary limit exceeded');boundary='----KeylaneFormBoundary'+serial.toString(36);marker=encoder.encode(boundary)}while(entries.some(e=>contains(e[2],marker)));
  let size=0;const chunks=[];function add(bytes){if(bytes.length>max-size)throw new RangeError('Body limit exceeded');size+=bytes.length;chunks.push(bytes)}
  for(const [name,value,bytes] of entries){let head='--'+boundary+'\r\nContent-Disposition: form-data; name="'+quote(name)+'"';if(typeof value!=='string')head+='; filename="'+quote(value.name)+'"\r\nContent-Type: '+(typeof value.type==='string' && /^[\x20-\x7e]+$/.test(value.type) ? value.type : 'application/octet-stream');add(encoder.encode(head+'\r\n\r\n'));add(bytes);add(encoder.encode('\r\n'))}
  add(encoder.encode('--'+boundary+'--\r\n'));const output=new Uint8Array(size);let i=0;for(const chunk of chunks){output.set(chunk,i);i+=chunk.length}return {bytes:output,type:'multipart/form-data; boundary='+boundary};
 }
 return serialize;
})
"""#)?.call(withArguments: [blobBytes])
}

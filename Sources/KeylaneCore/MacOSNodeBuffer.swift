import Foundation

enum MacOSNodeBuffer {
    static let root = "node_modules/@keylane/node-buffer"
    static let file = MacOSExtensionBuild.File(path: root + "/index.js", body: Data(source.utf8))
    static func file(for semantics: MacOSNodeSemantics) -> MacOSExtensionBuild.File {
        #if KEYLANE_LOCAL_STORE_TEST
        if semantics == .tinycast {
            let local = source.replacingOccurrences(of: "const tinycastBuffer = false;", with: "const tinycastBuffer = true;", options: .anchored)
            return .init(path: file.path, body: Data(local.utf8))
        }
        #endif
        return file
    }
    private static let source = #"""
const tinycastBuffer = false;
const MAX = tinycastBuffer ? 1024 * 1024 : 256 * 1024;
function length(n) { if (!Number.isInteger(n) || n < 0 || n > MAX) throw new RangeError('Invalid buffer size'); return n; }
function encoding(value) { const e = String(value || 'utf8').toLowerCase().replace(/[-_]/g, ''); if (e === 'utf8' || e === 'hex' || e === 'base64' || e === 'base64url' || e === 'latin1' || e === 'binary' || e === 'ascii' || e === 'utf16le' || e === 'ucs2') return e; throw new TypeError('Unknown encoding'); }
const alphabet='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
function decodeText(s, mode) {
  const e=encoding(mode);
  if (s.length > MAX * 2) throw new RangeError('Buffer budget');
  let outputLength=0;
  if(e==='utf8'){for(const c of s){const x=c.codePointAt(0);outputLength+=x<128?1:x<2048?2:x<65536?3:4;if(outputLength>MAX)throw new RangeError('Buffer budget');}}
  else if(e==='utf16le'||e==='ucs2') { if(s.length>MAX/2)throw new RangeError('Buffer budget'); }
  else if((e==='latin1'||e==='binary'||e==='ascii')&&s.length>MAX)throw new RangeError('Buffer budget');
  if(e==='utf8') return new TextEncoder().encode(s);
  if(tinycastBuffer && e==='hex') s=s.replace(/[^0-9a-f]/gi,'');
  if(e==='hex'){const a=[];for(let i=0;i+1<s.length&&/^[a-f\d]{2}$/i.test(s.slice(i,i+2));i+=2){if(a.length===MAX)throw new RangeError('Buffer budget');a.push(parseInt(s.slice(i,i+2),16));}return Uint8Array.from(a);}
  if(e==='base64'||e==='base64url'){let out=[], bits=0,n=0;for(const c of s.replace(/-/g,'+').replace(/_/g,'/')){let v=alphabet.indexOf(c);if(v<0){if(c==='=')break;continue;}bits=(bits<<6)|v;n+=6;if(n>=8){n-=8;if(out.length===MAX)throw new RangeError('Buffer budget');out.push((bits>>n)&255);}}return Uint8Array.from(out);}
  let a=[]; for(let i=0;i<s.length;i++){let c=s.charCodeAt(i);a.push(c&255);if(e==='utf16le'||e==='ucs2')a.push(c>>8);}return Uint8Array.from(a);
}
function encodeText(bytes,mode) {
 const e=encoding(mode);
 if(e==='hex')return Array.from(bytes,x=>x.toString(16).padStart(2,'0')).join('');
 if(e==='base64'||e==='base64url'){let s='';for(let i=0;i<bytes.length;i+=3){let a=bytes[i],b=bytes[i+1],c=bytes[i+2];s+=alphabet[a>>2]+alphabet[((a&3)<<4)|((b||0)>>4)]+(b===undefined?'=':alphabet[((b&15)<<2)|((c||0)>>6)])+(c===undefined?'=':alphabet[c&63]);}return e==='base64url'?s.replace(/\+/g,'-').replace(/\//g,'_').replace(/=+$/,''):s;}
 if(e==='utf8') { let out=''; for(let i=0;i<bytes.length;){const a=bytes[i];if(a<128){out+=String.fromCharCode(a);i++;continue;}let len=a>=194&&a<=223?2:a>=224&&a<=239?3:a>=240&&a<=244?4:0, cp=len===2?a&31:len===3?a&15:a&7, used=1;while(used<len&&i+used<bytes.length&&(bytes[i+used]&192)===128){const c=bytes[i+used];if(used===1&&((a===224&&c<160)||(a===237&&c>=160)||(a===240&&c<144)||(a===244&&c>=144)))break;cp=(cp<<6)|(c&63);used++;}if(!len||used!==len){out+='\ufffd';i+=used;continue;}out+=String.fromCodePoint(cp);i+=len;}return out; }
 let s='';if(e==='utf16le'||e==='ucs2'){for(let i=0;i+1<bytes.length;i+=2)s+=String.fromCharCode(bytes[i]|bytes[i+1]<<8);}else for(const x of bytes)s+=String.fromCharCode(!tinycastBuffer&&e==='ascii'?x&127:x);return s;
}
export class Buffer extends Uint8Array {
 constructor(input, offset, count) {
   if (typeof input === 'number') super(length(input));
   else if (input instanceof ArrayBuffer) { const start = offset === undefined ? 0 : Number(offset); if (!Number.isInteger(start) || start < 0 || start > input.byteLength) throw new RangeError('Invalid offset'); const n = count === undefined ? input.byteLength-start : Number(count); length(n); if (start+n > input.byteLength) throw new RangeError('Invalid length'); super(input,start,n); }
   else { if (input == null) throw new TypeError('Invalid input'); const n = length(input.length); super(n); for(let i=0;i<n;i++) this[i]=input[i]; }
 }
 static from(value, arg, count) {
  if(typeof value==='string'){if(value.length>MAX)throw new RangeError('Buffer budget');let bytes=decodeText(value,arg);length(bytes.length);return new Buffer(bytes);}
  if(value instanceof ArrayBuffer){const offset=arg===undefined?0:Number(arg), n=count===undefined?value.byteLength-offset:Number(count);length(n);return new Buffer(value,offset,n);}
  if(value&&value.type==='Buffer'&&Array.isArray(value.data))value=value.data;
  if(value==null||typeof value==='number'||typeof value==='boolean')throw new TypeError('Invalid buffer input');
  if(tinycastBuffer && !Array.isArray(value) && !(value instanceof Uint8Array))throw new TypeError('Invalid buffer input');
  return new Buffer(value);
 }
 static alloc(n, fill=0, enc){
  if(tinycastBuffer && Number.isSafeInteger(n) && n<0)n=0;
  const b=new Buffer(length(n));
  if(tinycastBuffer && typeof fill==='string'){
   // Allocation repeats one UTF-8 byte. Explicit fill still repeats the full pattern.
   if(fill.length>MAX)throw new RangeError('Buffer budget');
   fill=decodeText(fill.slice(0,2),'utf8')[0] ?? 0;
  }
  if(fill!==0)b.fill(fill,0,n,enc);
  return b;
 }
 static allocUnsafe(n){return Buffer.alloc(n);}
 static allocUnsafeSlow(n){return Buffer.alloc(n);}
 static isBuffer(x){return tinycastBuffer ? x instanceof Uint8Array : x instanceof Buffer;}
 static isEncoding(x){try{if(typeof x!=='string'||!x)return false;encoding(x);return true;}catch{return false;}}
 static byteLength(x,e){if(typeof x==='string'){let selected;try{selected=encoding(e)}catch{selected='utf8'}return decodeText(x,selected).length;}if(tinycastBuffer){
   if(Array.isArray(x))return x.length;
   return ArrayBuffer.isView(x) && !(x instanceof DataView) ? bufferViewLength.call(x) : 0;
  }
  if(x instanceof ArrayBuffer||ArrayBuffer.isView(x))return x.byteLength;throw new TypeError('Invalid input');}
 static concat(list,total){if(!Array.isArray(list))throw new TypeError('Invalid list');const n=total===undefined?list.reduce((x,b)=>x+b.length,0):total;const out=Buffer.alloc(n);let pos=0;for(const b of list){if(!(b instanceof Uint8Array))throw new TypeError('Invalid element');const part=b.subarray(0,Math.max(0,n-pos));out.set(part,pos);pos+=part.length;if(pos===n)break;}return out;}
 static compare(a,b){if(!(a instanceof Uint8Array)||!(b instanceof Uint8Array))throw new TypeError('Invalid input');for(let i=0;i<Math.min(a.length,b.length);i++)if(a[i]!==b[i])return a[i]<b[i]?-1:1;return Math.sign(a.length-b.length);}
 subarray(start,end){const x=super.subarray(start,end);return new Buffer(x.buffer,x.byteOffset,x.byteLength);}
 slice(start,end){return this.subarray(start,end);}
 toString(e,start=0,end=this.length){const part=tinycastBuffer ? this.subarray(start,end) : this.subarray(Math.max(0,start),Math.max(0,end));
  return encodeText(part,e);}
 write(value, offset=0, count=this.length-offset, mode='utf8'){
  const explicitCount=typeof arguments[2]==='number' && typeof offset!=='string';
  if(typeof offset==='string'){mode=offset;offset=0;count=this.length;}else if(typeof count==='string'){mode=count;count=this.length-offset;}
  if(typeof value!=='string')throw new TypeError('Expected string');if(value.length>MAX*2)throw new RangeError('Buffer budget');
  if(!Number.isInteger(offset)||offset<0||offset>this.length||!Number.isInteger(count)||count<0)throw new RangeError('Invalid range');
  const limit=Math.min(count,this.length-offset), e=encoding(mode);let bytes;
  if(tinycastBuffer){
   const prefix=decodeText(value,e).subarray(0,limit);
   this.set(prefix,offset);
   return explicitCount ? limit : prefix.length;
  }
  if(e==='utf8'){let parts=[],size=0;for(const character of value){const part=decodeText(character,e);if(size+part.length>limit)break;parts.push(part);size+=part.length;}bytes=new Uint8Array(size);let p=0;for(const part of parts){bytes.set(part,p);p+=part.length;}}
  else {bytes=decodeText(value,e).subarray(0,limit);if((e==='utf16le'||e==='ucs2')&&bytes.length%2)bytes=bytes.subarray(0,bytes.length-1);}
  this.set(bytes,offset);return bytes.length;
 }
 toJSON(){return {type:'Buffer',data:Array.from(this)};}
 equals(b){if(tinycastBuffer && !(b instanceof Uint8Array))return false;return Buffer.compare(this,b)===0;}
 compare(b,ts=0,te=b.length,ss=0,se=this.length){return Buffer.compare(this.subarray(ss,se),b.subarray(ts,te));}
 copy(target,ts=0,ss=0,se){
  const size=length(bufferViewLength.call(this));
  if(se===undefined)se=size;
  if(!(target instanceof Uint8Array))throw new TypeError('Invalid target');
  if(!Number.isInteger(ts)||ts<0||!Number.isInteger(ss)||ss<0||ss>size||!Number.isInteger(se)||se<0)throw new RangeError('Invalid range');
  const n=Math.min(Math.min(se,size)-ss,bufferViewLength.call(target)-ts);
  if(n<=0)return 0;
  const bytes=new Uint8Array(n);
  for(let i=0;i<n;i++)bytes[i]=this[ss+i];
  Uint8Array.prototype.set.call(target,bytes,ts);
  return n;
 }
 fill(value,start=0,end,e){
  const sizeOfView=length(bufferViewLength.call(this));
  if(end===undefined)end=sizeOfView;
  if(typeof value==='string'){
   if(typeof start==='string'){e=start;start=0;end=sizeOfView;}
   else if(typeof end==='string'){e=end;end=sizeOfView;}
  }
  if(!Number.isInteger(start)||start<0||!Number.isInteger(end)||end<0||end>sizeOfView)throw new RangeError('Invalid range');
  if(start>=end)return this;
  if(value==null||typeof value==='number'||typeof value==='boolean')return super.fill(Number(value),start,end);
  const pattern=typeof value==='string'?decodeText(value,e):value;
  const size=length(pattern.length);
  if(!size){
   if(value==='')return super.fill(0,start,end);
   throw new TypeError('Invalid fill pattern');
  }
  // Freeze the active prefix before mutating a possibly overlapping view.
  const bytes=new Uint8Array(Math.min(size,end-start));
  for(let i=0;i<bytes.length;i++)bytes[i]=pattern[i];
  for(let i=start;i<end;i++)this[i]=bytes[(i-start)%bytes.length];
  return this;
 }
}
const bufferViewLength=Object.getOwnPropertyDescriptor(Object.getPrototypeOf(Uint8Array.prototype),'length').get;
function range(b, offset, width) { if (!Number.isInteger(offset) || offset < 0 || offset + width > b.length) { const error=new RangeError('Offset out of bounds');error.code='ERR_OUT_OF_RANGE';throw error; } return new DataView(b.buffer,b.byteOffset,b.byteLength); }
for (const [suffix,width,getter,setter] of [['UInt8',1,'getUint8','setUint8'],['Int8',1,'getInt8','setInt8'],['UInt16',2,'getUint16','setUint16'],['Int16',2,'getInt16','setInt16'],['UInt32',4,'getUint32','setUint32'],['Int32',4,'getInt32','setInt32'],['Float',4,'getFloat32','setFloat32'],['Double',8,'getFloat64','setFloat64'],['BigUInt64',8,'getBigUint64','setBigUint64'],['BigInt64',8,'getBigInt64','setBigInt64']]) {
 for (const order of width===1?['']:['LE','BE']) {
  Buffer.prototype['read'+suffix+order]=function(offset=0){return range(this,offset,width)[getter](offset,order==='LE');};
  Buffer.prototype['write'+suffix+order]=function(value,offset=0){
   const view=range(this,offset,width);
   if(suffix.startsWith('Big')){if(typeof value!=='bigint')throw new TypeError('Expected bigint');const bits=BigInt(width*8);const signed=suffix.startsWith('BigInt');const lo=signed?-(1n<<(bits-1n)):0n, hi=signed?(1n<<(bits-1n))-1n:(1n<<bits)-1n;if(value<lo||value>hi){const e=new RangeError('Value out of range');e.code='ERR_OUT_OF_RANGE';throw e;}}
   else if(suffix.startsWith('UInt')||suffix.startsWith('Int')) {const n=Number(value), signed=suffix.startsWith('Int');const lo=signed?-(2**(width*8-1)):0,hi=signed?2**(width*8-1)-1:2**(width*8)-1;if(n<lo||n>hi){const e=new RangeError('Value out of range');e.code='ERR_OUT_OF_RANGE';throw e;}value=n;}
   view[setter](offset,value,order==='LE');return offset+width;
  };
 }
}
for(const sign of ['UInt','Int'])for(const order of ['LE','BE']){
 Buffer.prototype['read'+sign+order]=function(offset,width){if(!Number.isInteger(width)||width<1||width>6)throw new RangeError('Invalid width');range(this,offset,width);let n=0;for(let i=0;i<width;i++)n+=this[offset+i]*256**(order==='LE'?i:width-1-i);return sign==='Int'&&n>=2**(width*8-1)?n-2**(width*8):n;};
 Buffer.prototype['write'+sign+order]=function(value,offset,width){if(!Number.isInteger(width)||width<1||width>6)throw new RangeError('Invalid width');range(this,offset,width);let lo=sign==='Int'?-(2**(width*8-1)):0,hi=sign==='Int'?2**(width*8-1)-1:2**(width*8)-1;if(value<lo||value>hi)throw new RangeError('Invalid value');let n=value<0?value+2**(width*8):value;for(let i=0;i<width;i++){this[offset+(order==='LE'?i:width-1-i)]=n%256;n=Math.floor(n/256);}return offset+width;};
}
for(const width of [2,4,8])Buffer.prototype['swap'+(width*8)]=function(){if(this.length%width)throw new RangeError('Invalid buffer size');for(let i=0;i<this.length;i+=width)for(let j=0;j<width/2;j++){const a=this[i+j];this[i+j]=this[i+width-j-1];this[i+width-j-1]=a;}return this;};
// CommonJS wrappers discover the supported factories through enumeration.
for(const key of ['alloc','allocUnsafe','allocUnsafeSlow','byteLength','compare','concat','from','isBuffer','isEncoding']){
 Object.defineProperty(Buffer,key,{enumerable:true});
}
for(const key of Object.keys(Buffer.prototype)){
 if(/^(read|write)UInt/.test(key))Buffer.prototype[key.replace('UInt','Uint')]=Buffer.prototype[key];
}
export default {Buffer};
"""#
}

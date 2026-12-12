#!/usr/bin/env python3
import argparse,base64,hashlib,json,os,shutil,subprocess,tempfile,uuid
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--stage',type=Path,required=True);p.add_argument('--builder',type=Path,required=True);p.add_argument('--runner',type=Path,required=True);p.add_argument('--compiler',type=Path,required=True);args=p.parse_args()
def digest(b):return hashlib.sha256(b).hexdigest()
with tempfile.TemporaryDirectory(prefix='keylane-url-product-') as td:
 root=Path(td);builder=root/'keylane-extension-build';compiler=root/'esbuild';shutil.copyfile(args.builder,builder);builder.chmod(0o755);shutil.copyfile(args.compiler,compiler);compiler.chmod(0o755)
 assert subprocess.check_output([str(compiler),'--version'],text=True).strip()=='0.25.5'
 files={str(x.relative_to(args.stage)):x.read_bytes() for x in args.stage.rglob('*') if x.is_file()}
 util = Path(__file__).resolve().parent.parent / 'Sources/KeylaneCore/MacOSNodeUtil.swift'
 text = util.read_text().split('private static let source = #"""\n', 1)[1].split('\n"""#', 1)[0]
 assert files['node_modules/@keylane/node-util/index.js'] == text.encode(), 'stage does not contain the current util module'
 module = root / 'util.cjs'
 module.write_text(text.replace('export function ', 'function ').replace('export default ', 'module.exports = '))
 compare = root / 'compare.cjs'
 compare.write_text("""const a = require('./util.cjs').promisify, b = require('node:util').promisify;
async function exercise(p) {
 const owner = { value: 7, op(n, cb) { cb(null, this.value + n, 'ignored'); } };
 const original = (n, cb) => cb(null, n);
 const custom = async () => ({stdout: 'out', stderr: 'err'}); original[p.custom] = custom;
 const reject = new Error('example');
 const failed = await p(cb => cb(reject))().then(() => false, error => error === reject);
 const threw = await p(() => { throw reject; })().then(() => false, error => error === reject);
 return [await p(owner.op).call(owner, 3), failed, threw, p(original) === custom, await p(original)(), p.custom === Symbol.for('nodejs.util.promisify.custom')];
}
(async () => { const x = await exercise(a), y = await exercise(b); if (JSON.stringify(x) !== JSON.stringify(y)) throw Error(JSON.stringify({x,y})); console.log('PASS Node promisify differential'); })().catch(e => { console.error(e); process.exitCode=1 });
""")
 subprocess.run(['node',str(compare)],check=True,capture_output=True)

 no_view='''import util from "util"; import { promisify, isDeepStrictEqual } from "node:util";
export default async function(){if(!isDeepStrictEqual({workspace:{configPath:"file:///a"},label:"A"},{label:"A",workspace:{configPath:"file:///a"}})||isDeepStrictEqual({folderUri:"a"},{folderUri:"b"})||isDeepStrictEqual({x:{}},{x:"text"})||!isDeepStrictEqual({label:undefined},{label:undefined})||isDeepStrictEqual({label:undefined},{}))throw Error("deep equality");let o={v:9,f(n,cb){cb(null,this.v+n)}};const f=promisify(o.f);if(await f.call(o,2)!==11)throw Error("this or value");let marker=new Error("synthetic");try{await promisify(cb=>cb(marker))();throw Error("not rejected")}catch(e){if(e!==marker)throw e}const sample=()=>{};const custom=async()=>({stdout:"ok",stderr:""});sample[promisify.custom]=custom;if(util.promisify(sample)!==custom||(await custom()).stdout!=="ok")throw Error("custom");}'''
 view='''import {promisify} from "util";const c=require("node:util");
export default async function(){const f=promisify((x,cb)=>cb(null,x+1));if(c.promisify!==promisify)throw Error("identity");return {markdown:String(await f(4)),actions:[]}};export function onEvent(){return {markdown:"",actions:[]}}'''
 files['src/probe-no-view.js']=no_view.encode();files['src/probe-view.js']=view.encode()
 recipe=dict(schema=1,policy='restricted-jsc-build-v1',target='darwin-arm64',compilerVersion='0.25.5',compilerSHA256=digest(compiler.read_bytes()),helperSHA256=digest(builder.read_bytes()))
 def build(data,entries,views=None):
  plan=dict(files=[dict(path=k,body=base64.b64encode(v).decode()) for k,v in data.items()],entries=entries)
  if views:plan['viewEntries']=views
  query=dict(id=str(uuid.uuid4()),recipe=recipe,plan=plan)
  r,w=os.pipe()
  def setup():os.dup2(r,3);os.set_inheritable(3,True)
  process=subprocess.Popen([str(builder)],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,preexec_fn=setup,close_fds=False,env={'PATH':'/usr/bin:/bin'})
  os.close(r)
  try:out,err=process.communicate(json.dumps(query).encode(),timeout=40)
  finally:os.close(w)
  if process.returncode: raise RuntimeError(f'builder failed {process.returncode} {err.decode(errors="replace")}')
  result=json.loads(out);return {x['path']:base64.b64decode(x['body']) for x in result['commands']}
 compiled=build(files,['src/probe-no-view.js','src/probe-view.js'],['src/probe-view.js'])
 def run(args_list,payload):
  r,w=os.pipe()
  def setup():os.dup2(r,3);os.set_inheritable(3,True)
  process=subprocess.Popen([str(args.runner.resolve()),*args_list],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,preexec_fn=setup,close_fds=False)
  os.close(r)
  try:out,err=process.communicate(payload,timeout=25)
  finally:os.close(w)
  if process.returncode:raise RuntimeError(f'runner {args_list} failed {process.returncode}: {err.decode(errors="replace")}')
  return json.loads(out)
 no=run([],json.dumps(dict(source=compiled['src/probe-no-view.js'].decode(),preferences={},toast=False,clipboard=False)).encode())
 assert no['effects']==[],no
 view=run(['--reviewed-view-session'],(json.dumps(dict(session=str(uuid.uuid4()),sequence=0,source=compiled['src/probe-view.js'].decode(),capabilities=[],mode='view'))+'\n').encode())
 snapshot=json.loads(view['snapshot']);assert snapshot['markdown']=='5',snapshot
 files['src/probe-unsupported.js'] = b'import {parseArgs} from "util"; globalThis.x = parseArgs();'
 try: build(files, ['src/probe-unsupported.js'])
 except RuntimeError: pass
 else: raise AssertionError('unsupported named import must fail')
 print('PASS production BuildHelper -> no-view/view JSC: promisify, this, rejection and custom; no effects')

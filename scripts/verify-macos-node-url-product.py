#!/usr/bin/env python3
import argparse,base64,hashlib,json,os,shutil,subprocess,tempfile,uuid
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--stage',type=Path,required=True);p.add_argument('--builder',type=Path,required=True);p.add_argument('--runner',type=Path,required=True);p.add_argument('--compiler',type=Path,required=True);args=p.parse_args()
def digest(b):return hashlib.sha256(b).hexdigest()
with tempfile.TemporaryDirectory(prefix='keylane-url-product-') as td:
 root=Path(td);builder=root/'keylane-extension-build';compiler=root/'esbuild';shutil.copyfile(args.builder,builder);builder.chmod(0o755);shutil.copyfile(args.compiler,compiler);compiler.chmod(0o755)
 assert subprocess.check_output([str(compiler),'--version'],text=True).strip()=='0.25.5'
 files={str(x.relative_to(args.stage)):x.read_bytes() for x in args.stage.rglob('*') if x.is_file()}
 no_view='''import {fileURLToPath,pathToFileURL} from "node:url";
export default async function(){const u=new URL("vscode-remote://ssh-remote%2Bhost/home/a%20b?x=1");u.searchParams.set("x","한");let f=pathToFileURL("/tmp/a 한");if(u.host!=="ssh-remote%2Bhost" || fileURLToPath(f)!=="/tmp/a 한" || !u.href.endsWith("?x=%ED%95%9C"))throw Error("URL assertion");}'''
 view='''import {URL as ImportedURL, URLSearchParams as Params} from "url";
export default function(){const u=new ImportedURL("vscode-remote://ssh-remote%2Bhost/a?x=1");u.searchParams.set("x","two");const p=new Params("a=1&a=2");if(URL!==ImportedURL||p.getAll("a").length!==2)throw Error("URL identity");return {markdown:u.href,actions:[]};};export function onEvent(){return {markdown:"",actions:[]}}'''
 files['src/probe-no-view.js']=no_view.encode();files['src/probe-view.js']=view.encode();files['src/probe-empty.js']=b'export default function() {}'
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
 compiled=build(files,['src/probe-no-view.js','src/probe-view.js','src/probe-empty.js'],['src/probe-view.js'])
 baseline={k:v for k,v in files.items() if not k.startswith('node_modules/@keylane/node-url/')}
 baseline=build(baseline,['src/probe-empty.js'])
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
 snapshot=json.loads(view['snapshot']);assert snapshot['markdown']=='vscode-remote://ssh-remote%2Bhost/a?x=two',snapshot
 print('PASS production BuildHelper -> no-view/view JSC; no effects; URL sizes bytes:',len(compiled['src/probe-empty.js']),len(baseline['src/probe-empty.js']))

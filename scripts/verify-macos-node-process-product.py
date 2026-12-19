#!/usr/bin/env python3
import argparse,base64,hashlib,json,os,re,shutil,signal,subprocess,tempfile,uuid
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--stage',type=Path,required=True);p.add_argument('--builder',type=Path,required=True);p.add_argument('--runner',type=Path,required=True);p.add_argument('--compiler',type=Path,required=True);args=p.parse_args()
def digest(b):return hashlib.sha256(b).hexdigest()
with tempfile.TemporaryDirectory(prefix='keylane-url-product-') as td:
 root=Path(td);builder=root/'keylane-extension-build';compiler=root/'esbuild';shutil.copyfile(args.builder,builder);builder.chmod(0o755);shutil.copyfile(args.compiler,compiler);compiler.chmod(0o755)
 assert subprocess.check_output([str(compiler),'--version'],text=True).strip()=='0.25.5'
 files={str(x.relative_to(args.stage)):x.read_bytes() for x in args.stage.rglob('*') if x.is_file()}
 process_source = (Path(__file__).resolve().parent.parent/'Sources/KeylaneCore/MacOSNodeProcess.swift').read_text()
 os_source = (Path(__file__).resolve().parent.parent/'Sources/KeylaneCore/MacOSNodeOS.swift').read_text()
 def process_part(name):
  return process_source.split('let '+name+' = #"""\n',1)[1].split('\n"""#',1)[0]
 default = process_part('source').replace(r'\#(uptime)', 'clock() / 1e9').replace(r'\#(events)', process_part('nodeEvents'))
 assert files['node_modules/@keylane/node-process/index.js'] == default.encode()
 assert files['node_modules/@keylane/node-process/globals.js'] == process_part('globals').encode()
 value=os_source.split('private static let source = #"""\n',1)[1].split('\n"""#',1)[0]
 signal_block=os_source.split("darwinSignalTable:",1)[1].split("private static let jsSignals",1)[0]
 signal_names=re.findall(r'\("(SIG[A-Z0-9]+)",\s*SIG[A-Z0-9]+\)', signal_block)
 assert len(signal_names)==len(set(signal_names))==31
 value=value.replace(r'\#(jsSignals)', ','.join(f'{name}:{int(getattr(signal,name))}' for name in signal_names))
 assert files['node_modules/@keylane/node-os/index.js']==value.encode()
 no_view='''import proc, {hrtime,platform,cwd,env} from "node:process"; import os, {type as osType, endianness, devNull} from "os"; const other = require("process");const osOther=require("node:os");
export default async function(){if(proc!==process||other.default!==proc||platform!=="darwin"||cwd()!=="/"||env.HOME!==undefined||os.platform()!=="darwin"||osType()!=="Darwin"||osOther.platform()!=="darwin"||endianness()!=="LE"||devNull!=="/dev/null"||osOther.endianness()!=="LE"||osOther.devNull!=="/dev/null")throw Error("metadata");let start=hrtime();let a=hrtime.bigint();for(let i=0;i<10000;i++)Math.sqrt(i);let b=hrtime.bigint();let d=hrtime(start);if(b<a||d.length!==2||d[0]<0||d[1]<0||d[1]>=1e9||typeof __keylaneMonotonicNS!=="undefined")throw Error("clock");if(process.pid!==1||process.ppid!==0||process.execPath!==""||typeof process.kill!=="undefined"||typeof process.exit!=="undefined")throw Error("host leakage");env.CROSS_CONTEXT_TEST="private"; }'''
 view='''import proc from "process";import {platform} from "node:os";
export default function(){if(process!==proc||platform()!=="darwin"||process.env.CROSS_CONTEXT_TEST!==undefined||process.env.HOME!==undefined||process.cwd()!=="/")throw Error("isolation");let a=process.hrtime.bigint();let d=process.hrtime();let z=process.hrtime.bigint();let tuple=BigInt(d[0])*1000000000n+BigInt(d[1]);if(a<0n||z<a||tuple<a||tuple>z||d[1]<0||d[1]>=1e9)throw Error("clock");return {markdown:process.platform,actions:[]}};export function onEvent(){return {markdown:"",actions:[]}}'''
 files['src/probe-no-view.js']=no_view.encode();files['src/probe-view.js']=view.encode()
 files['src/probe-legacy.js']=b'export default function(){return {markdown:"legacy",actions:[]}};export function onEvent(){return {markdown:"",actions:[]}}'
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
 snapshot=json.loads(view['snapshot']);assert snapshot['markdown']=='darwin',snapshot
 assert not snapshot.get('effects') and not snapshot.get('dataRequests'),snapshot
 menu=run(['--reviewed-view-session'],(json.dumps(dict(session=str(uuid.uuid4()),sequence=0,source=compiled['src/probe-view.js'].decode(),capabilities=[],mode='menuBar'))+'\n').encode())
 assert json.loads(menu['snapshot'])['markdown']=='darwin'
 old={k:v for k,v in files.items() if not k.startswith(('node_modules/@keylane/node-process/', 'node_modules/@keylane/node-url/'))}
 legacy=build(old,['src/probe-legacy.js'])['src/probe-legacy.js']
 old_view=run(['--reviewed-view-session'],(json.dumps(dict(session=str(uuid.uuid4()),sequence=0,source=legacy.decode(),capabilities=[],mode='view'))+'\n').encode())
 assert json.loads(old_view['snapshot'])['markdown']=='legacy'
 old['src/probe-legacy-no-view.js'] = b'export default function() {}'
 old_no_view=build(old,['src/probe-legacy-no-view.js'])['src/probe-legacy-no-view.js']
 old_result=run([],json.dumps(dict(source=old_no_view.decode(),preferences={},toast=False,clipboard=False)).encode())
 assert old_result['effects']==[]
 print('PASS production BuildHelper -> no-view/view/menu JSC: process/os, isolated env, monotonic clock, legacy source; no effects')

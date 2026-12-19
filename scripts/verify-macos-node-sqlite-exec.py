#!/usr/bin/env python3
import argparse,base64,hashlib,json,os,shutil,sqlite3,subprocess,tempfile,uuid
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--stage',type=Path,required=True);p.add_argument('--builder',type=Path,required=True);p.add_argument('--runner',type=Path,required=True);p.add_argument('--compiler',type=Path,required=True);args=p.parse_args()
def digest(b):return hashlib.sha256(b).hexdigest()
with tempfile.TemporaryDirectory(prefix='keylane-url-product-') as td:
 root=Path(td);builder=root/'keylane-extension-build';compiler=root/'esbuild';shutil.copyfile(args.builder,builder);builder.chmod(0o755);shutil.copyfile(args.compiler,compiler);compiler.chmod(0o755)
 assert subprocess.check_output([str(compiler),'--version'],text=True).strip()=='0.25.5'
 files={str(x.relative_to(args.stage)):x.read_bytes() for x in args.stage.rglob('*') if x.is_file()}
 sqlite_file = Path(__file__).resolve().parent.parent/'Sources/KeylaneCore/MacOSNodeSQLiteExec.swift'
 adapter = sqlite_file.read_text().split('private static let source = #"""\n', 1)[1].split('\n"""#', 1)[0]
 files['node_modules/@keylane/sqlite-select-exec/index.js']=adapter.encode()
 database = sqlite_file.read_text().split('private static let databaseSource = #"""\n', 1)[1].split('\n"""#', 1)[0]
 files['node_modules/@keylane/sqlite-select-exec/sqlite.js']=database.encode()
 db=root/'synthetic.sqlite'
 with sqlite3.connect(db) as connection:
  connection.executescript("CREATE TABLE migrations(domain TEXT, step INTEGER); INSERT INTO migrations VALUES ('WorkspaceDb', 34), ('Other', 3);")
 encoded=base64.b64encode(db.read_bytes()).decode()
 checks='''import {execFile} from "@keylane/sqlite-select-exec/index.js";import {promisify} from "util";import {executeSQL} from "@raycast/utils";
const run=promisify(execFile), db="/assets/synthetic.sqlite";
const query="SELECT MAX(step) FROM migrations WHERE domain = 'WorkspaceDb';";
async function checks() {
 const result=await run("sqlite3",["--init","/dev/null",db,query]);if(result.stdout!=="34\\n"||result.stderr!=="")throw Error("version");
 const rows=await executeSQL(db,"SELECT step FROM migrations WHERE domain = 'WorkspaceDb'");if(rows.length!==1||rows[0].step!==34)throw Error("executeSQL");
 const callback=await new Promise((resolve,reject)=>{const child=execFile("sqlite3",["--init","/dev/null",db,query],(error,stdout,stderr)=>error?reject(error):resolve([stdout,stderr]));if(child!==undefined)reject(Error("unexpected ChildProcess"))});if(callback[0]!=="34\\n"||callback[1]!=="")throw Error("callback");
 let denied=0;
 for (const [file,args,opts] of [
  ["sh",["--init","/dev/null",db,query]], ["sqlite3",["--init","/dev/null","/Users/synthetic/private.sqlite",query]],
  ["sqlite3",["--init","/dev/null",db,"DELETE FROM migrations"]], ["sqlite3",["--init","/dev/null",db,"SELECT 1; SELECT 2"]],
  ["sqlite3",["--init","/dev/null",db,"SELECT domain,step FROM migrations"]], ["sqlite3",["--init","/dev/null",db,query],{cwd:"/"}],
  ["sqlite3",["--init","/dev/null","/assets/missing.sqlite",query]], ["sqlite3",["--init","/dev/null",db,".tables"]],
  ["sqlite3",["--init","/dev/null","/selection/00000000-0000-0000-0000-000000000001",query]],
  ["sqlite3",["--init","/dev/null","/selection/------------------------------------",query]]]) {try {await run(file,args,opts)} catch (_) {denied++}}
 if(denied!==10)throw Error("negative checks " + denied);
 const unchanged=await executeSQL(db,query);if(unchanged[0]["MAX(step)"]!==34)throw Error("database changed");
}
'''
 no_view=checks+'export default async function(){await checks()}';
 view=checks+'export default async function(){await checks();return {markdown:"sqlite-ok",actions:[]}};export function onEvent(){return {markdown:"",actions:[]}}';
 no_grant='''import {execFile} from "@keylane/sqlite-select-exec/index.js";import {promisify} from "util";export default async function(){try{await promisify(execFile)("sqlite3",["--init","/dev/null","/assets/synthetic.sqlite","SELECT 1"])}catch(_){return}throw Error("missing grant accepted")}'''
 selected = '''import React, {useEffect,useState} from "react";import {Detail} from "@raycast/api";import runtime from "@keylane/reviewed-view";import {execFile} from "@keylane/sqlite-select-exec/index.js";import {promisify} from "util";
const token="/selection/00000000-0000-0000-0000-000000000001";const sql="SELECT MAX(step) FROM migrations WHERE domain = 'WorkspaceDb';";
function Command(){const [text,setText]=useState("pending");useEffect(()=>{promisify(execFile)("sqlite3",["--init","/dev/null",token,sql]).then(r=>setText(r.stdout.trim()),()=>setText("denied"))},[]);return React.createElement(Detail,{markdown:text})}
export default ()=>runtime.start(Command);export const onEvent=runtime.onEvent;'''
 files['src/probe-no-view.js']=no_view.encode();files['src/probe-view.js']=view.encode();files['src/probe-denied.js']=no_grant.encode();files['src/probe-selection.js']=selected.encode()
 recipe=dict(schema=1,policy='restricted-jsc-build-v1',target='darwin-arm64',compilerVersion='0.25.5',compilerSHA256=digest(compiler.read_bytes()),helperSHA256=digest(builder.read_bytes()))
 def build(data,entries,views=None,*,local_sqlite=False):
  plan=dict(files=[dict(path=k,body=base64.b64encode(v).decode()) for k,v in data.items()],entries=entries)
  if views:plan['viewEntries']=views
  if local_sqlite:plan['localSQLiteImports']=True
  query=dict(id=str(uuid.uuid4()),recipe=recipe,plan=plan)
  r,w=os.pipe()
  def setup():os.dup2(r,3);os.set_inheritable(3,True)
  process=subprocess.Popen([str(builder)],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,preexec_fn=setup,close_fds=False,env={'PATH':'/usr/bin:/bin'})
  os.close(r)
  try:out,err=process.communicate(json.dumps(query).encode(),timeout=40)
  finally:os.close(w)
  if process.returncode: raise RuntimeError(f'builder failed {process.returncode} {err.decode(errors="replace")}')
  result=json.loads(out);return {x['path']:base64.b64decode(x['body']) for x in result['commands']}
 compiled=build(files,['src/probe-no-view.js','src/probe-view.js','src/probe-denied.js','src/probe-selection.js'],['src/probe-view.js','src/probe-selection.js'])
 def run(args_list,payload):
  r,w=os.pipe()
  def setup():os.dup2(r,3);os.set_inheritable(3,True)
  process=subprocess.Popen([str(args.runner.resolve()),*args_list],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,preexec_fn=setup,close_fds=False)
  os.close(r)
  try:out,err=process.communicate(payload,timeout=25)
  finally:os.close(w)
  if process.returncode:raise RuntimeError(f'runner {args_list} failed {process.returncode}: {err.decode(errors="replace")}')
  return json.loads(out)
 no=run([],json.dumps(dict(source=compiled['src/probe-no-view.js'].decode(),preferences={},toast=False,clipboard=False,packagedAssets={'/assets/synthetic.sqlite':encoded},sqlite=True)).encode())
 assert no['effects']==[],no
 view=run(['--reviewed-view-session'],(json.dumps(dict(session=str(uuid.uuid4()),sequence=0,source=compiled['src/probe-view.js'].decode(),capabilities=['files.assets.read','data.sqlite.read'],assets={'/assets/synthetic.sqlite':encoded},mode='view'))+'\n').encode())
 snapshot=json.loads(view['snapshot']);assert snapshot['markdown']=='sqlite-ok',snapshot
 def selected_case(allowed, source=compiled['src/probe-selection.js']):
  r,w=os.pipe()
  def setup():os.dup2(r,3);os.set_inheritable(3,True)
  process=subprocess.Popen([str(args.runner.resolve()),'--reviewed-view-session'],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,preexec_fn=setup,close_fds=False)
  os.close(r); session=str(uuid.uuid4())
  try:
   start=dict(session=session,sequence=0,source=source.decode(),capabilities=['view.render','data.sqlite.selection.read'],mode='view')
   process.stdin.write((json.dumps(start)+'\n').encode());process.stdin.flush()
   first=json.loads(process.stdout.readline()); snapshot=json.loads(first['snapshot']); requests=snapshot.get('dataRequests',[])
   assert len(requests)==1 and requests[0]['kind']=='sqlite', snapshot
   request=requests[0]; assert request['url']=='/selection/00000000-0000-0000-0000-000000000001'
   # Fixture host either supplies explicitly selected synthetic bytes or refuses a stale reference.
   data={'id':request['id'],'sqlite':{'database':encoded,'statement':request['statement']}} if allowed else {'id':request['id'],'error':'unavailable'}
   response=dict(session=session,sequence=1,event={'kind':'data'},data=data)
   process.stdin.write((json.dumps(response)+'\n').encode());process.stdin.flush()
   second=json.loads(process.stdout.readline()); observed=json.loads(second['snapshot'])
   assert observed.get('markdown')==('34' if allowed else 'denied'), observed
   process.stdin.close(); assert process.wait(timeout=10)==0
  finally:
   os.close(w)
   if process.poll() is None: process.kill();process.wait()
 selected_case(True);selected_case(False)
 files['src/probe-ambient-child.js'] = b'import {execFile} from "child_process"; globalThis.x = execFile;'
 try: build(files, ['src/probe-ambient-child.js'])
 except RuntimeError: pass
 else: raise AssertionError('unreviewed child_process import unexpectedly succeeded')
 # The public aliases must resolve only with the exact reviewed modules and explicit opt-in.
 files['src/spawn.js']=b"""
import cp, {spawn} from 'child_process';
import {spawn as alias, spawnSync} from 'node:child_process';
export default async function() {
  const args = ['--init', '/dev/null', '/assets/synthetic.sqlite', 'SELECT MAX(step) FROM migrations'];
  if (alias !== spawn || cp.spawnSync !== spawnSync) throw Error('alias mismatch');
  const result = spawnSync('sqlite3', args, {encoding:'buffer'});
  if (result.status !== 0 || result.pid !== 0 || result.signal !== null ||
      result.stdout.toString() !== '34\\n' || result.output[1] !== result.stdout ||
      result.stderr.length || result.output[2] !== result.stderr) throw Error('sync result');
  for (const [file, options] of [['sqlite3', undefined], ['sh', undefined], ['sqlite3', {shell:true}]]) {
    const child = spawn(file, args, options);
    const events = [];
    let output = '';
    child.stdout.on('data', bytes => { output += bytes.toString(); });
    child.stderr.on('data', () => events.push('unexpected stderr'));
    for (const event of ['spawn', 'exit', 'error']) child.on(event, () => events.push(event));
    const status = await new Promise(resolve => child.once('close', resolve));
    const ok = file === 'sqlite3' && !options;
    if (status !== (ok ? 0 : 1) || child.exitCode !== status || child.pid !== 0 ||
        output !== (ok ? '34\\n' : '') || events.join() !== (ok ? 'spawn,exit' : 'error')) {
      throw Error('spawn lifecycle');
    }
  }
}
"""
 files['src/spawn-selection.js']=(selected.split("function Command()",1)[0]+"""
import {spawn} from 'node:child_process';
function Command() {
  const [text, setText] = useState('pending');
  useEffect(() => {
    const child = spawn('sqlite3', ['--init','/dev/null',token,sql]);
    let value = '', failed = false;
    child.stdout.on('data', chunk => { value += chunk.toString(); });
    child.on('error', () => { failed = true; });
    child.on('close', status => {
      if (failed && status === 1 && !value) setText('denied');
      else setText(!failed && status === 0 ? value.trim() : 'invalid');
    });
  }, []);
  return React.createElement(Detail,{markdown:text});
}
export default ()=>runtime.start(Command);
export const onEvent=runtime.onEvent;
""").encode()
 spawn_view='src/spawn-selection.js'
 probes=build(files,['src/spawn.js',spawn_view],[spawn_view],local_sqlite=True)
 for allowed in (True,False):selected_case(allowed,probes[spawn_view])
 source=probes['src/spawn.js'].decode()
 reply=run([],json.dumps(dict(source=source,preferences={},toast=False,clipboard=False,
                               packagedAssets={'/assets/synthetic.sqlite':encoded},sqlite=True)).encode())
 assert reply['effects']==[],reply
 denied=run([],json.dumps(dict(source=compiled['src/probe-denied.js'].decode(),preferences={},toast=False,clipboard=False,packagedAssets={'/assets/synthetic.sqlite':encoded},sqlite=False)).encode())
 assert denied['effects']==[]
 print('PASS production BuildHelper + actual in-memory SQLite, view/no-view, restricted CLI shape, spawn and spawnSync, selected reference and stale denial; no effects')

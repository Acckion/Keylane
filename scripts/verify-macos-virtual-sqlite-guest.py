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
 no_grant='''import {execFile} from "@keylane/sqlite-select-exec/index.js";import {promisify} from "util";import {executeSQL} from "@raycast/utils";export default async function(){let denied=0;try{await promisify(execFile)("sqlite3",["--init","/dev/null","/assets/synthetic.sqlite","SELECT 1"])}catch(_){denied++}try{await executeSQL("//Library/Application Support/Zed/db/0-stable/db.sqlite","SELECT 1")}catch(_){denied++}if(denied!==2)throw Error("missing grant or no-view virtual path accepted")}'''
 selected = '''import React, {useEffect,useState} from "react";import {Detail} from "@raycast/api";import runtime from "@keylane/reviewed-view";import {executeSQL} from "@raycast/utils";
import {execFile} from "@keylane/sqlite-select-exec/index.js";import {promisify} from "util";
import fs from "fs";
const sql="SELECT MAX(step) FROM migrations WHERE domain = 'WorkspaceDb';";
function Command(props){if(typeof globalThis.__keylaneVirtualSQLite!=="undefined")throw Error("host flag leaked");const [text,setText]=useState("pending");useEffect(()=>{const db=props.arguments.db;
 if(typeof globalThis.__keylaneDatabaseAlias!=="undefined")throw Error("alias leaked");
 if(fs.existsSync(db)!==(props.arguments.prebound==="yes"))throw Error("wrong database visibility");
 const query=props.arguments.method==="execFile"
   ? promisify(execFile)("sqlite3",["--init","/dev/null",db,sql]).then(result=>result.stdout.trim())
   : executeSQL(db,sql).then(rows=>String(rows[0]["MAX(step)"]));
 query.then(value=>{
   if(!fs.existsSync(db)||fs.existsSync(db+".other"))throw Error("unexpected database visibility");
   try{fs.readFileSync(db);throw Error("database bytes exposed")}catch(error){if(!error.code)throw error}
   fs.exists(db,found=>setText(found?value:"missing"));
 },()=>setText(fs.existsSync(db)?"unexpected":"denied"))},[]);return React.createElement(Detail,{markdown:text})}
export default ()=>runtime.start(Command);export const onEvent=runtime.onEvent;'''
 files['src/probe-no-view.js']=no_view.encode();files['src/probe-view.js']=view.encode();files['src/probe-denied.js']=no_grant.encode();files['src/probe-selection.js']=selected.encode()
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
 def selected_case(optin, allowed, name, method="executeSQL", invalid=False, alias=None):
  r,w=os.pipe()
  def setup():os.dup2(r,3);os.set_inheritable(3,True)
  process=subprocess.Popen([str(args.runner.resolve()),'--reviewed-view-session'],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,preexec_fn=setup,close_fds=False)
  os.close(r); session=str(uuid.uuid4())
  try:
   start=dict(session=session,sequence=0,source=compiled['src/probe-selection.js'].decode(),capabilities=['view.render','data.sqlite.selection.read'],mode='view',virtualSQLite=optin,databaseAlias=alias,arguments={'db':name,'method':method,'prebound':'yes' if alias==name else 'no'})
   process.stdin.write((json.dumps(start)+'\n').encode());process.stdin.flush()
   first=json.loads(process.stdout.readline()); snapshot=json.loads(first['snapshot']); requests=snapshot.get('dataRequests',[])
   if not optin or invalid:
    assert not requests and snapshot.get('markdown')=='denied', snapshot
    process.stdin.close(); assert process.wait(timeout=10)==0
    return
   assert len(requests)==1 and requests[0]['kind']=='sqlite', snapshot
   request=requests[0]; assert request['url']==name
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
 for method in ("executeSQL", "execFile"):
  name = "//Library/Application Support/Zed/db/0-stable/db.sqlite"
  selected_case(True,True,name,method)
  selected_case(True,False,name,method)
  selected_case(True,False,name.replace("db.sqlite","unknown.sqlite"),method)
  selected_case(False,False,name,method)
  selected_case(True,True,name,method,alias=name)
  selected_case(True,False,name,method,alias=name)
  selected_case(True,False,name,method,alias=name+".other")
 for bad in ["/Users/synthetic/db", "//uSeRs/db", "//selection/db", "/support/db", "//assets/db",
             "/Library/../db", "/Library//db", "relative/db", "/Library/db\x7f"]:
  selected_case(True,False,bad,"execFile",invalid=True)
 try:
  run(['--reviewed-view-session'],(json.dumps(dict(session=str(uuid.uuid4()),sequence=0,source=compiled['src/probe-selection.js'].decode(),capabilities=['view.render'],mode='view',virtualSQLite=True,arguments={'db':'/virtual/db'}))+'\n').encode())
 except RuntimeError as error:
  assert 'failed 71' in str(error), error
 else: raise AssertionError('virtual SQLite accepted without selected capability')

 files['src/probe-ambient-child.js'] = b'import {execFile} from "child_process"; globalThis.x = execFile;'
 try: build(files, ['src/probe-ambient-child.js'])
 except RuntimeError: pass
 else: raise AssertionError('unreviewed child_process import unexpectedly succeeded')
 denied=run([],json.dumps(dict(source=compiled['src/probe-denied.js'].decode(),preferences={},toast=False,clipboard=False,packagedAssets={'/assets/synthetic.sqlite':encoded},sqlite=False)).encode())
 assert denied['effects']==[]
 print('PASS guest executeSQL and promisified execFile explicit virtual opt-in and default denial via actual view helper; host responses synthetic')

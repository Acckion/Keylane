#!/usr/bin/env python3
"""Offline WHATWG URL probe: verified npm tarballs, product esbuild flags, real JSC."""
import argparse
import base64
import hashlib
import json
from pathlib import Path
import subprocess
import tarfile
import tempfile
import textwrap

root = Path(__file__).resolve().parent.parent
parser = argparse.ArgumentParser()
parser.add_argument('--compiler', type=Path, required=True)
parser.add_argument('--archives', type=Path, required=True)
args = parser.parse_args()
compiler = str(args.compiler.resolve())
assert subprocess.check_output([compiler, '--version'], text=True).strip() == '0.25.5'
packages = {
 'whatwg-url-14.2.0.tgz': ('whatwg-url', 'De72GdQZzNTUBBChsXueQUnPKDkg/5A5zp7pFDuQAj5UFoENpiACU0wlCvzpAGnTkj++ihpKwKyYewn/XNUbKw=='),
 'tr46-5.1.1.tgz': ('tr46', 'hdF5ZgjTqgAntKkklYw0R03MG2x/bSzTtkxmIRw/sTNV8YXsCJ1tfLAX23lhxhHJlEf3CRCOCGGWw3vI3GaSPw=='),
 'punycode-2.3.1.tgz': ('punycode', 'vYt7UD1U9Wg6138shLtLOvdAu+8DsC/ilFtEVHcH+wydcSpNE20AfSOduf6MkRFahL5FY7X1oU7nKVZFtfq8Fg=='),
 'webidl-conversions-7.0.0.tgz': ('webidl-conversions', 'VwddBukDzu71offAQR975unBIGqfKZpM+8ZX6ySk8nYhVoo5CYaZyzt3YBvYtRtO+aoGlqxPg/B87NGVZ/fu6g==')}
def swift_raw(text, key):
 return text.split('private static let ' + key + ' = #"""\n', 1)[1].split('\n"""#', 1)[0]
web = (root/'Sources/KeylaneCore/MacOSNodeWebURL.swift').read_text()
path = (root/'Sources/KeylaneCore/MacOSNodePath.swift').read_text()
helper = (root/'Sources/KeylaneExtensionRunHelper/RuntimeDataBindings.swift').read_text()
bootstrap = textwrap.dedent(helper.split('func installRuntimeTextEncoder(in context: JSContext) {', 1)[1].split('context.evaluateScript("""\n', 1)[1].split('\n        """)', 1)[0])
with tempfile.TemporaryDirectory(prefix='keylane-whatwg-') as tmp:
 base=Path(tmp); url=base/'node_modules/@keylane/node-url'; url.mkdir(parents=True)
 for key, name in [('api','index.js'), ('core','core.cjs'), ('utf8','utf8.cjs'), ('globals','globals.js')]: (url/name).write_text(swift_raw(web,key))
 legacy = (root/'Sources/KeylaneCore/MacOSNodeLegacyURL.swift').read_text()
 (url/'legacy.js').write_text(swift_raw(legacy, 'parser') + '\n' + swift_raw(legacy, 'formatter'))
 query = base/'node_modules/@keylane/node-querystring'
 query.mkdir()
 (query/'index.js').write_text(swift_raw((root/'Sources/KeylaneCore/MacOSNodeQueryString.swift').read_text(), 'source'))
 pathdir=base/'node_modules/@keylane/node-path';pathdir.mkdir();(pathdir/'index.js').write_text(swift_raw(path,'source'))
 for filename,(name,digest) in packages.items():
  data=(args.archives/filename).read_bytes(); assert base64.b64encode(hashlib.sha512(data).digest()).decode()==digest
  package=url/'node_modules'/name;package.mkdir(parents=True)
  with tarfile.open(args.archives/filename, 'r:gz') as archive:
   for member in archive.getmembers():
    if not member.isfile(): continue
    relative=Path(member.name).relative_to('package')
    assert '..' not in relative.parts and not relative.is_absolute()
    target=package/relative;target.parent.mkdir(parents=True, exist_ok=True);target.write_bytes(archive.extractfile(member).read())
 harness='''const output = [];
const remote = new URL('vscode-remote://ssh-remote%2Bhost/home/a%20b?windowId=old');
remote.searchParams.set('windowId','_blank'); output.push(remote.protocol, remote.host, remote.pathname, remote.href);
remote.searchParams.append('x','한 +'); remote.searchParams.delete('windowId'); output.push(remote.href);
const p = new URLSearchParams('x=a+b&x=two'); p.append('x','한'); output.push(p.getAll('x'), p.toString());
for (const value of ['/tmp/한 a#b?', '/tmp/a%20', '/tmp/a/']) { const u = pathToFileURL(value); output.push(u.href, fileURLToPath(u), fileURLToPath(u.href)); }
output.push(new URL('../b?x=1', 'https://EXAMPLE.com/a/c').href, new URL('file:///tmp/%2e%2e/a').pathname);
for (const value of ['file:///tmp/a%2Fb','file://remote/tmp/a','https://example.com/a','file:///tmp/%zz']) { try { fileURLToPath(value); output.push('unexpected'); } catch(e) { output.push(e.code || e.name); } }
globalThis.answer=JSON.stringify(output);
'''
 (base/'entry.js').write_text('import { fileURLToPath, pathToFileURL, URL as ImportedURL, URLSearchParams as ImportedParams } from "url";\nconst common = require("node:url");\nif (URL !== ImportedURL || URLSearchParams !== ImportedParams || common.URL !== URL) throw new Error("identity");\n'+harness)
 cmd=[compiler,'entry.js','--bundle','--platform=neutral','--format=iife','--main-fields=module,main','--legal-comments=inline','--inject:./node_modules/@keylane/node-url/globals.js','--alias:url=./node_modules/@keylane/node-url/index.js','--alias:node:url=./node_modules/@keylane/node-url/index.js','--outfile=out.js','--metafile=meta.json','--log-level=error']
 subprocess.run(cmd,cwd=base,check=True,capture_output=True)
 assert json.loads((base/'meta.json').read_text())['outputs']['out.js']['imports']==[]
 (base/'node-reference.cjs').write_text('const { fileURLToPath, pathToFileURL } = require("node:url");\n'+harness+'\nconsole.log(globalThis.answer);')
 expected=subprocess.check_output(['node',str(base/'node-reference.cjs')],text=True).strip()
 (base/'bootstrap.js').write_text(bootstrap)
 (base/'run.swift').write_text('''import Foundation
import JavaScriptCore
let bootstrap = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
let script = try String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8)
func context(_ prelude: String = "") -> JSContext { let c = JSContext()!; c.evaluateScript(bootstrap); c.evaluateScript(prelude); return c }
let c = context(); c.evaluateScript(script)
if let e = c.exception { fatalError("URL script: \\(e)") }
if c.evaluateScript("typeof TextDecoder").toString() != "undefined" { fatalError("private decoder leaked") }
print(c.objectForKeyedSubscript("answer")!.toString()!)
let old = context("globalThis.TextDecoder = class ExistingDecoder { constructor(){} decode(){return ''} }; globalThis.originalDecoder = TextDecoder")
old.evaluateScript(script)
old.exception = nil
if !old.evaluateScript("TextDecoder === originalDecoder").toBool() { fatalError("preexisting decoder was not preserved") }
let conflict = context("globalThis.URL = 123")
conflict.evaluateScript(script)
if conflict.exception == nil || conflict.objectForKeyedSubscript("URL").toInt32() != 123 { fatalError("existing URL overwritten") }
let locked = context("Object.defineProperty(globalThis, 'URLSearchParams', {value: undefined, configurable: false})")
locked.evaluateScript(script)
if locked.exception == nil { fatalError("locked global accepted") }
locked.exception = nil
if locked.evaluateScript("typeof URL").toString() != "undefined" { fatalError("partial global install retained") }
''')
 result=subprocess.check_output(['swift','-module-cache-path',str(base/'cache'),str(base/'run.swift'),str(base/'bootstrap.js'),str(base/'out.js')],text=True).strip()
 assert json.loads(result)==json.loads(expected),(result,expected)
 print('PASS: SRI archives, esbuild/JSC URL+params, Node comparison, decoder restore and global conflict; bytes=',(base/'out.js').stat().st_size)

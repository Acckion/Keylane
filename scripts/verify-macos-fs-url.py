#!/usr/bin/env python3
"""Offline WHATWG URL probe: verified npm tarballs, product esbuild flags, real JSC."""
import argparse
import os
import re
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
 for module, path in [('Buffer','node-buffer/index.js'), ('StringDecoder','node-string-decoder/index.js'),
                      ('Events','node-events/index.js'), ('ReadableStream','node-stream/readable.js'),
                      ('WritableStream','node-stream/writable.js')]:
  dest = base/'node_modules/@keylane'/path
  dest.parent.mkdir(parents=True, exist_ok=True)
  dest.write_text(swift_raw((root/'Sources/KeylaneCore'/('MacOSNode'+module+'.swift')).read_text(), 'source'))
 asset_source = (root/'Sources/KeylaneCore/MacOSReviewedRaycastAssets.swift').read_text()
 assets = asset_source.split('private static let source = #"""\n',1)[1].split('\n    """#',1)[0]
 constants = re.findall(r'\("([A-Z_]+)", ([A-Z_]+)\)', asset_source.split('constantValues:',1)[1].split('private static let jsConstants',1)[0])
 assert len(constants) == 12
 assets = assets.replace(r'\#(jsConstants)', ','.join(name+':'+str(getattr(os,key)) for name,key in constants))
 assets = assets.replace('import * as keylaneAPI from "@raycast/api";', 'import * as keylaneAPI from "./mock.js";')
 (base/'assets.js').write_text('const tinycastFS = false;\n' + assets)
 (base/'mock.js').write_text('export function __keylaneReadCacheIndex(){ return undefined; }')
 (base/'entry.js').write_text("""import {existsSync} from './assets.js';
const u = s => new URL(s); const out = [existsSync('/assets/a b'),existsSync(u('file:///assets/a%20b')),existsSync(u('file:///assets/a%2520b')),existsSync(u('file:///assets/%2fprivate')),existsSync(u('file://example.test/assets/a')),existsSync(u('https://example.test/assets/a')),existsSync('/assets/../private'),existsSync('/private/a')]; globalThis.answer=JSON.stringify(out);
""")
 subprocess.run([compiler,'entry.js','--bundle','--platform=neutral','--format=iife','--main-fields=module,main','--inject:./node_modules/@keylane/node-url/globals.js','--outfile=out.js','--log-level=error'],cwd=base,check=True)
 (base/'bootstrap.js').write_text(bootstrap + "\nglobalThis.keylane={listAssetDirectory:p=>p==='/assets/a b'?{kind:'file'}:null};")
 (base/'run.swift').write_text("""import Foundation
import JavaScriptCore
let c=JSContext()!; c.evaluateScript(try String(contentsOfFile:CommandLine.arguments[1],encoding:.utf8));c.evaluateScript(try String(contentsOfFile:CommandLine.arguments[2],encoding:.utf8));if let e=c.exception{fatalError("\\(e)")};print(c.objectForKeyedSubscript("answer")!.toString()!)
""")
 answer=subprocess.check_output(['swift','-module-cache-path',str(base/'cache'),str(base/'run.swift'),str(base/'bootstrap.js'),str(base/'out.js')],text=True).strip()
 assert json.loads(answer)==[True,True,False,False,False,False,False,False],answer
 print('PASS real WHATWG URL + scoped assets JSC: '+answer)

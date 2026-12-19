#!/usr/bin/env python3
"""Compile synthetic URL imports with pinned esbuild and run them in JavaScriptCore."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
parser = argparse.ArgumentParser()
parser.add_argument('--compiler', type=Path, required=True)
args = parser.parse_args()
compiler = str(args.compiler.resolve())
assert subprocess.check_output([compiler, '--version'], text=True).strip() == '0.25.5'
source = (root / 'Sources/KeylaneCore/MacOSNodeFileURL.swift').read_text().split('private static let source = #"""\n', 1)[1].split('\n"""#', 1)[0]
with tempfile.TemporaryDirectory(prefix='keylane-file-url-') as tmp:
    base = Path(tmp)
    module = base / 'node_modules/@keylane/node-url/index.js'
    module.parent.mkdir(parents=True)
    module.write_text(source)
    (base / 'comparison.cjs').write_text(source.replace('export function fileURLToPath', 'function fileURLToPath') + '\nmodule.exports = fileURLToPath;\n')
    (base / 'differential.cjs').write_text("""const actual = require('./comparison.cjs'), expected = require('node:url').fileURLToPath;
const samples = ['file:///tmp/a%20b', 'file:///tmp/%ED%95%9C%EA%B8%80', 'file://localhost/tmp/a?x#y', 'file:///tmp/a%5Cb', 'file:tmp/a', 'file:///tmp/%2e%2e/a', 'file://%6cocalhost/tmp/a', 'file:///tmp//a', 'file:///tmp/a//../b', 'file:///C:/..', 'file:///a:folder/..', 'file:///tmp/a%2Fb', 'file://remote/tmp/a', 'https://example.com', 'file:///tmp/%zz', 'file://user@localhost/tmp/a', 'file://localhost:/tmp/a', 'not-a-url'];
const read = f => { try { return ['ok', f()]; } catch(e) { return ['error', e.code || e.name]; } };
for (const input of samples) {
  const a = read(() => actual(input)), b = read(() => expected(input));
  if (JSON.stringify(a) !== JSON.stringify(b)) throw Error(JSON.stringify({input, a, b}));
}
console.log(`PASS: ${samples.length} file URL cases match Node`);
""")
    subprocess.run(['node', str(base / 'differential.cjs')], cwd=base, check=True)
    (base / 'entry.js').write_text('''import { fileURLToPath } from "url";
const { fileURLToPath: convert } = require("node:url");
globalThis.answer = [fileURLToPath("file:///tmp/a%20b"), convert("file:///tmp/%ED%95%9C")].join("|");
''')
    command = [compiler, 'entry.js', '--bundle', '--platform=neutral', '--format=iife', '--outfile=out.js', '--metafile=out.json', '--log-level=error', '--alias:url=./node_modules/@keylane/node-url/index.js', '--alias:node:url=./node_modules/@keylane/node-url/index.js']
    subprocess.run(command, cwd=base, check=True, capture_output=True)
    assert json.loads((base / 'out.json').read_text())['outputs']['out.js']['imports'] == []
    (base / 'eval.swift').write_text('''import Foundation
import JavaScriptCore
let context = JSContext()!
context.evaluateScript(try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8))
if let error = context.exception { fatalError("\\(error)") }
print(context.objectForKeyedSubscript("answer")!.toString()!)
''')
    result = subprocess.check_output(['swift', '-module-cache-path', str(base / 'cache'), str(base / 'eval.swift'), str(base / 'out.js')], text=True)
    assert result.strip() == '/tmp/a b|/tmp/한', result
    (base / 'entry.js').write_text('import { URL } from "url"; globalThis.result = new URL("file:///tmp");')
    rejected = subprocess.run(command, cwd=base, capture_output=True, text=True)
    assert rejected.returncode != 0 and 'No matching export' in rejected.stderr, rejected.stderr
    print('PASS: ESM/CJS fileURLToPath -> JSC; unsupported named URL import rejected')

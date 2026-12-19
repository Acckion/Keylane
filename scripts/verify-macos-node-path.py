#!/usr/bin/env python3
"""Synthetic path import probe; pass the pinned esbuild 0.25.5 executable."""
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
swift_source = (root / 'Sources/KeylaneCore/MacOSNodePath.swift').read_text()
module = swift_source.split('private static let source = #"""\n', 1)[1].split('\n"""#', 1)[0]
with tempfile.TemporaryDirectory(prefix='keylane-path-fixture-') as tmp:
    base = Path(tmp)
    path = base / 'node_modules/@keylane/node-path/index.js'
    path.parent.mkdir(parents=True)
    path.write_text(module)
    (base / 'differential.cjs').write_text("""const actual = require('./node_modules/@keylane/node-path/index.js');
const expected = require('node:path').posix;
let paths = [''];
for (let len = 0; len < 4; len++) paths.push(...paths.filter(p => p.length === len).flatMap(p => ['a', '.', '/'].map(c => p + c)));
for (const path of paths) {
  for (const method of ['normalize', 'basename', 'dirname', 'extname', 'isAbsolute']) {
    if (actual[method](path) !== expected[method](path)) throw Error(method + ' ' + JSON.stringify(path));
  }
  if (JSON.stringify(actual.parse(path)) !== JSON.stringify(expected.parse(path))) throw Error('parse ' + JSON.stringify(path));
  for (const suffix of paths) {
    if (actual.basename(path, suffix) !== expected.basename(path, suffix)) throw Error('basename ' + JSON.stringify([path, suffix]));
  }
}
const values = [undefined, null, '', '.', 'txt', '.txt', '/', 'x/y', 0, 1, true, [], {}];
for (const dir of values) for (const root of values) for (const base of values) for (const ext of values) {
  const input = {dir, root, base, name: 'n', ext};
  const result = f => { try { let value = f(input); return [typeof value, value]; } catch (e) { return ['error', e.name]; } };
  if (JSON.stringify(result(actual.format)) !== JSON.stringify(result(expected.format))) throw Error('format ' + JSON.stringify(input));
}
for (const value of [undefined, null, 3, false, '', '/a', {}, []]) {
  if (actual.toNamespacedPath(value) !== value) throw Error('toNamespacedPath identity');
}
console.log(`PASS: ${paths.length} paths, ${paths.length ** 2} basename pairs, ${values.length ** 4} format combinations`);
""")
    subprocess.run(['node', str(base / 'differential.cjs')], cwd=base, check=True)
    (base / 'entry.js').write_text('''import path, { join, parse, format, toNamespacedPath } from "node:path";
const common = require("path");
globalThis.answer = [path.resolve("a"), join("/a", "../b"), common.basename("/a.txt", ".txt"), parse("/a/x.txt").name, format({dir:"/a",name:"x",ext:"txt"}), toNamespacedPath("/a")].join("|");
''')
    command = [compiler, 'entry.js', '--bundle', '--platform=neutral', '--format=iife', '--legal-comments=inline', '--outfile=out.js', '--metafile=out.json']
    aliases = ['--alias:path=./node_modules/@keylane/node-path/index.js', '--alias:node:path=./node_modules/@keylane/node-path/index.js']
    subprocess.run(command + aliases, cwd=base, check=True, capture_output=True)
    compiled = (base / 'out.js').read_text()
    assert 'Copyright Joyent, Inc. and other Node contributors.' in compiled
    assert 'Permission is hereby granted' in compiled
    meta = json.loads((base / 'out.json').read_text())
    assert meta['outputs']['out.js']['imports'] == []
    (base / 'eval.swift').write_text('''import Foundation
import JavaScriptCore
let context = JSContext()!
context.evaluateScript(try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8))
if let error = context.exception { fatalError("\\(error)") }
print(context.objectForKeyedSubscript("answer")!.toString()!)
''')
    result = subprocess.check_output(['swift', '-module-cache-path', str(base / 'cache'), str(base / 'eval.swift'), str(base / 'out.js')], text=True)
    assert result.strip() == '/a|/b|a|x|/a/x.txt|/a', result
    path.unlink()
    failed = subprocess.run(command + aliases, cwd=base, capture_output=True, text=True)
    assert failed.returncode != 0 and 'Could not resolve' in failed.stderr
    print('PASS: pinned esbuild ESM/CJS -> JavaScriptCore; absent module fails closed')

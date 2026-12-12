import Foundation

/// No process launch. Synchronous queries use only the sealed SQLite asset bridge.
package enum MacOSNodeSQLiteExec {
    package static let root = "node_modules/@keylane/sqlite-select-exec"
    package static let file = MacOSExtensionBuild.File(path: root + "/index.js", body: Data(source.utf8))
    static func file(for profile: MacOSNodeSemantics) -> MacOSExtensionBuild.File {
        #if KEYLANE_LOCAL_STORE_TEST
        if profile == .tinycast {
            let trial = source.replacingOccurrences(of: "const register = null;",
                with: "import { register } from '@keylane/node-process/children.js';", options: .anchored)
            return .init(path: file.path, body: Data(trial.utf8))
        }
        #endif
        return file
    }

    package static let databaseFile = MacOSExtensionBuild.File(path: root + "/sqlite.js", body: Data(databaseSource.utf8))
    private static let databaseSource = #"""
import { Buffer } from '@keylane/node-buffer/index.js';

function denied() {
  const error = new Error('Expected a read-only SQLite asset and an authorized SELECT');
  error.code = 'EACCES';
  return error;
}
function select(path, sql) {
  const query = globalThis.keylane?.querySQLite;
  if (typeof query !== 'function') throw denied();
  const result = query(path, sql);
  if (typeof result !== 'string') throw denied();
  const rows = JSON.parse(result);
  if (!Array.isArray(rows)) throw denied();
  return rows;
}
function asset(path) {
  if (typeof path !== 'string' || !path.startsWith('/assets/') || /[\\\0]/.test(path) ||
      path.split('/').slice(1).some(part => !part || part === '.' || part === '..') ||
      new TextEncoder().encode(path).length > 1025) throw denied();
}
function statement(sql) {
  if (typeof sql !== 'string' || !/^\s*select\b/i.test(sql) || /[\0?$:@]/.test(sql) ||
      new TextEncoder().encode(sql).length > 4096) throw denied();
}

// The bridge sends rows without column metadata. Check scalar arity on empty
// results with a non-evaluated subquery, under the same native query budget.
export function scalarRows(path, sql) {
  asset(path);
  statement(sql);
  const rows = select(path, sql);
  if (!rows.length) select(path, 'SELECT (' + sql.trim().replace(/;$/, '') + '\n) WHERE 0');
  return rows;
}

export class DatabaseSync {
  #path;
  constructor(path, options) {
    if (options?.readOnly !== true || Object.keys(options).some(k => k !== 'readOnly')) throw denied();
    asset(path);
    select(path, 'SELECT 1');
    this.#path = path;
  }
  prepare(sql) {
    if (!this.#path) throw denied();
    statement(sql);
    const all = (...args) => {
      if (!this.#path || args.length) throw denied();
      return select(this.#path, sql).map(row => {
        const result = Object.create(null);
        for (const [name, value] of Object.entries(row)) {
          result[name] = value && typeof value === 'object' && typeof value.$bytes === 'string'
            ? new Uint8Array(Buffer.from(value.$bytes, 'base64')) : value;
        }
        return result;
      });
    };
    return Object.freeze({ all, get: (...args) => all(...args)[0] });
  }
  close() {
    if (!this.#path) throw denied();
    this.#path = undefined;
  }
}
export default Object.freeze({ DatabaseSync });
"""#
    private static let source = #"""
const register = null;
import EventEmitter from '@keylane/node-events/index.js';
import { Readable } from '@keylane/node-stream/index.js';
import { scalarRows } from './sqlite.js';
import { Buffer } from '@keylane/node-buffer/index.js';
import { executeSQL } from '@raycast/utils';
const custom = Symbol.for('nodejs.util.promisify.custom');
function denied(message) { const error = new Error(message); error.code = 'EACCES'; return error; }
function permittedReference(path) {
  if (typeof path !== 'string' || path.includes('\0') || path.includes('\\') || new TextEncoder().encode(path).length > 1025) return false;
  if (/^\/selection\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/iu.test(path)) return true;
  // Match validVirtualName. Only executeSQL's opted-in broker can resolve
  // these names, and only against an exact user-selected database reference.
  if (!path.startsWith('/') || /[\x00-\x1f\x7f-\x9f]/.test(path)) return false;
  const parts = path.slice(path.startsWith('//') ? 2 : 1).split('/');
  if (parts.some(part => !part || part === '.' || part === '..')) return false;
  if (path.startsWith('/assets/')) return true;
  return !['assets', 'support', 'selection', 'users'].includes(parts[0].toLowerCase());
}
async function run(file, args, options) {
  if (file !== 'sqlite3' || !Array.isArray(args) || args.length !== 4 || args[0] !== '--init' || args[1] !== '/dev/null' ||
      !permittedReference(args[2]) || typeof args[3] !== 'string' || (options !== undefined && options !== null)) {
    throw denied('SQLite execution is limited to authorized database references');
  }
  const rows = await executeSQL(args[2], args[3]);
  return { stdout: formatRows(rows), stderr: '' };
}
function formatRows(rows) {
  if (!Array.isArray(rows)) throw denied('SQLite result is not available');
  let output = '';
  for (const row of rows) {
    if (!row || typeof row !== 'object' || Array.isArray(row)) throw denied('SQLite result shape is not supported');
    const values = Object.values(row);
    if (values.length !== 1 || (values[0] !== null && !['string', 'number'].includes(typeof values[0]))) {
      throw denied('SQLite result shape is not supported');
    }
    output += (values[0] === null ? '' : String(values[0])) + '\n';
  }
  return output;
}
export function execFile(file, args, options, callback) {
  if (typeof options === 'function' && callback === undefined) { callback = options; options = undefined; }
  if (typeof callback !== 'function') throw new TypeError('A callback is required');
  run(file, args, options).then(result => callback(null, result.stdout, result.stderr), error => callback(error, '', ''));
}
execFile[custom] = run;
// A virtual child for the same authorized, single-column query as execFile.
// The optional registry cancels delivery, never an OS process or an in-flight host query.
export function spawn(file, args, options) {
  const child = new EventEmitter();
  const stdout = new Readable(), stderr = new Readable();
  Object.assign(child, { pid: 0, killed: false, stdin: null, stdout, stderr, stdio: [null, stdout, stderr],
    exitCode: null, signalCode: null });
  const drained = [stdout, stderr].map(stream => new Promise(resolve => {
    stream.once('end', () => stream.destroy());
    stream.once('close', resolve);
  }));
  let settled = false;
  const release = register?.(child, signal => {
    child.killed = true;
    finish(null, signal);
  });
  function finish(code, signal = null) {
    if (settled) return;
    settled = true;
    release?.();
    child.signalCode = signal;
    child.exitCode = code;
    for (const stream of [stdout, stderr]) {
      stream.push(null);
      if (stream.readableFlowing === null && !stream.listenerCount('readable')) stream.resume();
    }
    Promise.all(drained).then(() => {
      if (code === 0 || signal) child.emit('exit', code, signal);
      child.emit('close', code, signal);
    });
  }
  const task = register ? Promise.resolve().then(() => settled ? null : run(file, args, options))
                        : run(file, args, options);
  task.then(result => {
    if (settled) return;
    child.emit('spawn');
    if (settled) return;
    if (result.stdout) stdout.push(result.stdout);
    finish(0);
  }, error => {
    if (settled) return;
    finish(1);
    child.emit('error', error);
  });
  return child;
}

export function execFileSync(file, args, options = {}) {
  if (file !== 'sqlite3' || !Array.isArray(args) || args.length !== 4 || args[0] !== '--init' ||
      args[1] !== '/dev/null' || !options || typeof options !== 'object' || Array.isArray(options) ||
      Object.keys(options).some(k => k !== 'encoding')) throw denied('Unsupported SQLite invocation');
  const encoding = options.encoding;
  if (![undefined, 'utf8', 'utf-8', 'buffer', null].includes(encoding)) throw denied('Unsupported SQLite output');
  const text = formatRows(scalarRows(args[2], args[3]));
  return encoding === null || encoding === 'buffer' ? Buffer.from(text) : text;
}
export function spawnSync(file, args, options) {
  const stdout = execFileSync(file, args, options);
  const stderr = typeof stdout === 'string' ? '' : Buffer.alloc(0);
  return {
    pid: 0, status: 0, signal: null, error: undefined,
    stdout, stderr, output: [null, stdout, stderr]
  };
}
export default Object.freeze({ execFile, execFileSync, spawn, spawnSync });
"""#
}

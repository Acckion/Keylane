import Foundation

/// Restricted SQLite adapter. Trial builds also stage a separately gated process client.
package enum MacOSNodeSQLiteExec {
    package static let root = "node_modules/@keylane/sqlite-select-exec"
    package static let file = MacOSExtensionBuild.File(path: root + "/index.js", body: Data(source.utf8))
    static func file(for profile: MacOSNodeSemantics) -> MacOSExtensionBuild.File {
        #if KEYLANE_LOCAL_STORE_TEST
        if profile == .tinycast {
            var trial = source.replacingOccurrences(of: "const register = null;",
                with: "import { register, signalNames } from '@keylane/node-process/children.js';", options: .anchored)
            guard let start = trial.range(of: "export function execFile("),
                  let end = trial.range(of: "execFile[custom] = run;", range: start.upperBound..<trial.endIndex)
            else { return file }
            trial.replaceSubrange(start.lowerBound..<end.upperBound, with: trialCommands)
            guard let exports = trial.range(of: "export default Object.freeze(") else { return file }
            trial = trial[..<exports.lowerBound].replacingOccurrences(of: "export function ", with: "function ") + processExports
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
    #if KEYLANE_LOCAL_STORE_TEST
    // Replace only the callback wrapper. Ordinary builds retain their exact module bytes.
    private static let trialCommands = #"""
import * as applicationAPI from '@raycast/api';
function invalid() { return denied('Expected an authorized SQLite SELECT'); }
function commandArgs(command) {
  // Five whole literal words. No escapes, concatenation, substitutions or shell.
  if (typeof command !== 'string' || command.length > 5200 ||
      /[\x00-\x1f\x7f-\x9f\u2028\u2029\\$`;&|<>]/.test(command)) throw invalid();
  const words = [];
  for (let rest = command; rest.length;) {
    const match = /^(?:'([^']*)'|"([^"]*)"|([a-zA-Z0-9._\/-]+))(?: +|$)/.exec(rest);
    if (!match || words.length === 5) throw invalid();
    words.push(match[1] ?? match[2] ?? match[3]);
    rest = rest.slice(match[0].length);
  }
  const [file, flag, init, path, sql] = words;
  if (words.length !== 5 || file !== 'sqlite3' || flag !== '--init' || init !== '/dev/null' ||
      !permittedReference(path) || !/^ *select\b/i.test(sql) || /[?:@]/.test(sql) ||
      new TextEncoder().encode(sql).length > 4096) throw invalid();
  return [flag, init, path, sql];
}
function outputOptions(options) {
  if (options == null) return {};
  if (typeof options !== 'object' || Array.isArray(options) ||
      Reflect.ownKeys(options).some(key => key !== 'encoding')) throw invalid();
  const { encoding } = options;
  if (![undefined, null, 'buffer', 'utf8', 'utf-8'].includes(encoding)) throw invalid();
  return { encoding };
}
export function execSync(command, options) {
  try { return execFileSync('sqlite3', commandArgs(command), outputOptions(options)); }
  catch { throw invalid(); }
}

// A Tinycast-style thenable, without a shell, pipes or an OS PID. Cancellation
// suppresses delivery even if the broker has already started the query.
function queryChild(file, argumentsForQuery, options, callback, perform = run) {
  if (typeof options === 'function' && callback === undefined) { callback = options; options = undefined; }
  if (callback !== undefined && typeof callback !== 'function') throw new TypeError('Expected a callback');
  const child = { killed: false, stdout: null, stderr: null, on() { return child; } };
  let resolve, reject;
  const result = new Promise((yes, no) => { resolve = yes; reject = no; });
  let settled = false;
  const release = register(child, signal => {
    child.killed = true;
    finish(Object.assign(new Error('Query cancelled'), { code: 'ECANCELED', signal, killed: true }));
  });
  function finish(error, output) {
    if (settled) return;
    settled = true;
    release();
    if (error) reject(error);
    else resolve(output);
  }
  // Snapshot input before returning the handle. A caller may reuse its argv or
  // options immediately, while cancellation can still win before the query.
  function failure() {
    if (file === 'open') return Object.assign(new Error('Application handoff cancelled or unavailable'), {code:'EACCES'});
    if (file === 'afplay') return Object.assign(new Error('Packaged sound unavailable'), {code:'EACCES'});
    return invalid();
  }
  let encoding, args;
  try {
    encoding = outputOptions(options).encoding;
    args = argumentsForQuery();
  } catch { finish(failure()); }
  Promise.resolve().then(async () => {
    if (settled) return;
    try {
      const { stdout, stderr } = await perform(file, args);
      if (settled) return;
      const encode = s => encoding === null || encoding === 'buffer' ? Buffer.from(s) : s;
      finish(null, { stdout: encode(stdout), stderr: encode(stderr), status: 0, signal: null });
    } catch { finish(failure()); }
  });
  if (callback) result.then(value => callback(null, value.stdout, value.stderr), error => callback(error, '', ''));
  return Object.assign(child, { then: result.then.bind(result), catch: result.catch.bind(result) });
}
export function exec(command, options, callback) {
  // Route literal macOS app handoffs through the foreground interaction
  // broker. Both endpoints are rechecked by the host. Never evaluate a shell.
  const pair = typeof command === 'string' && /^open -a "([^"\r\n]+)" "([^"\r\n]+)"$/.exec(command);
  if (pair) {
    const [, opener, target] = pair;
    return queryChild('open', () => [target, opener], options, callback, async () => {
      if (!globalThis.keylane?.applicationPaths?.includes(target) ||
          !globalThis.keylane.applicationPaths.includes(opener)) throw invalid();
      await applicationAPI.open(target, opener);
      return {stdout:'', stderr:''};
    });
  }
  // Recognize only a literal packaged WAV. No host path is opened or command executed.
  const host = globalThis.keylane;
  const prefix = 'afplay "' + (host?.environment?.assetsPath ?? '/assets') + '/';
  if (host?.playAsset && typeof command === 'string' && command.startsWith(prefix) && command.endsWith('"')) {
    const name = command.slice(prefix.length, -1);
    if (/^[A-Za-z0-9_ .-]+\.wav$/i.test(name)) {
      return queryChild('afplay', () => [name], {encoding: options?.encoding},
        typeof options === 'function' ? options : callback, () => {
          if (!host.playAsset(name)) throw invalid();
          return {stdout:'', stderr:''};
        });
    }
  }
  return queryChild('sqlite3', () => commandArgs(command), options, callback);
}
export function execFile(file, args, options, callback) {
  return queryChild(file, () => {
    if (!Array.isArray(args) || args.length !== 4) throw invalid();
    return [args[0], args[1], args[2], args[3]];
  }, options, callback);
}
for (const invoke of [exec, execFile]) {
  invoke[custom] = (...args) => {
    const child = invoke(...args);
    const promise = child.then(({ stdout, stderr }) => ({ stdout, stderr }));
    promise.child = child;
    return promise;
  };
}
"""#
    #endif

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

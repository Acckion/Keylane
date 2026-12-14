import Foundation

/// Per-context virtual process metadata, with no host environment or process controls.
enum MacOSNodeProcess {
    static let root = "node_modules/@keylane/node-process"
    static let files = files(for: .node)

    static func files(for semantics: MacOSNodeSemantics) -> [MacOSExtensionBuild.File] {
        #if KEYLANE_LOCAL_STORE_TEST
        if semantics == .tinycast {
            return makeFiles(uptime: "Date.now() / 1000", events: trialEvents + "\n" + trialWait,
                             controls: "import { kill } from './children.js'; export { kill }; virtualProcess.kill = kill;")
                + [childRegistry]
        }
        #endif
        return makeFiles(uptime: "clock() / 1e9", events: nodeEvents)
    }

    private static func makeFiles(uptime: String, events: String, controls: String = "") -> [MacOSExtensionBuild.File] {
        let source = #"""
const values = Object.create(null);
export const env = new Proxy(values, {
  set(target, key, value) {
    if (typeof key !== 'string') throw new TypeError('Environment keys must be strings');
    if (typeof value === 'symbol') throw new TypeError('Environment values cannot be symbols');
    target[key] = String(value);
    return true;
  }
});
export const platform = 'darwin';
export const arch = 'arm64';
const workingDirectory = typeof globalThis.keylane?.readSupport === 'function' ? '/support' : '/';
export function cwd() { return workingDirectory; }
// Snapshot once per guest. Host names, environment and process controls stay private.
const identity = globalThis.keylane?.processIdentity;
const groupIDs = identity ? Array.from(identity.groups) : [];
function credentials() {
  if (!identity) {
    const error = new Error('Process identity permission denied');
    error.code = 'ERR_ACCESS_DENIED';
    throw error;
  }
  return identity;
}
export function getuid() { return credentials().uid; }
export function getgid() { return credentials().gid; }
export function geteuid() { return credentials().euid; }
export function getegid() { return credentials().egid; }
export function getgroups() { credentials(); return groupIDs.slice(); }
const clock = globalThis.__keylaneMonotonicNS;
delete globalThis.__keylaneMonotonicNS;
if (typeof clock !== 'function') throw new Error('Monotonic clock unavailable');
export function uptime() { return \#(uptime); }
// These are guest stream façades, not descriptors 1 and 2 of the helper process.
function guestWriter(level) {
  return Object.freeze({
    isTTY: false, columns: 80,
    write(chunk) {
      let text = String(chunk);
      if (text.endsWith('\n')) text = text.slice(0, -1);
      globalThis.console?.[level]?.(text);
    }
  });
}
export const stdout = guestWriter('log');
export const stderr = guestWriter('error');
export const pid = 1, ppid = 0, execPath = '';
// Compatibility constants only. No executable, input pipe or helper statistics.
// The tinycast key names the virtual process compatibility profile.
export const versions = { node: '22.0.0', v8: '12.0.0', tinycast: '1' };
export const version = 'v' + versions.node;
export const argv0 = 'node';
export const argv = [argv0, 'extension'];
export const execArgv = [];
export const title = 'keylane-extension';
export const stdin = {
  isTTY: false,
  on() {},
  pause() {},
  resume() {}
};
export function memoryUsage() {
  return { heapUsed: 0, heapTotal: 0, external: 0, arrayBuffers: 0, rss: 0 };
}

export function hrtime(previous) {
  const now = clock();
  let seconds = Math.floor(now / 1e9), nanos = Math.floor(now % 1e9);
  if (previous !== undefined) {
    if (!Array.isArray(previous)) { const error = new TypeError('time must be an array'); error.code = 'ERR_INVALID_ARG_TYPE'; throw error; }
    if (previous.length !== 2) { const error = new RangeError('time must have two items'); error.code = 'ERR_OUT_OF_RANGE'; throw error; }
    seconds -= previous[0]; nanos -= previous[1];
    if (nanos < 0) { seconds--; nanos += 1e9; }
  }
  return [seconds, nanos];
}
hrtime.bigint = () => BigInt(Math.floor(clock()));
// Guest-only bounded event subscriptions; never registers host signal handlers.
\#(events)

export function nextTick(callback, ...args) { queueMicrotask(() => callback(...args)); }
// Keep warnings on the current JavaScript console. Never send warning text to a host effect.
export function emitWarning(value) {
  const message = String(value);
  console.warn(message);
}
const virtualProcess = { env, cwd, getuid, getgid, geteuid, getegid, getgroups, hrtime, uptime, stdin, stdout, stderr, pid, ppid, execPath,
  version, versions, argv0, argv, execArgv, title, memoryUsage, nextTick, emitWarning, on, once, addListener, off, removeListener, removeAllListeners, listeners, emit, [Symbol.toStringTag]: 'process' };
Object.defineProperties(virtualProcess, {
  platform: { value: platform, enumerable: true, configurable: true },
  arch: { value: arch, enumerable: true, configurable: true }
});
\#(controls)
export default virtualProcess;
"""#
        return [
            .init(path: root + "/index.js", body: Data(source.utf8)),
            .init(path: root + "/globals.js", body: Data(globals.utf8))
        ]
    }

    #if KEYLANE_LOCAL_STORE_TEST
    // Reserve a disjoint range for virtual handles, even after a child exits.
    static let childRegistry = MacOSExtensionBuild.File(path: root + "/children.js", body: Data(#"""
const running = new Map();
const systemSignal = globalThis.keylane?.trialProcess;
const virtualBase = 0x40000000;
let sequence = systemSignal ? virtualBase : 1;
export const signalNames = " HUP INT QUIT ILL TRAP ABRT EMT FPE KILL BUS SEGV SYS PIPE ALRM TERM URG STOP TSTP CONT CHLD TTIN TTOU IO XCPU XFSZ VTALRM PROF WINCH INFO USR1 USR2"
  .split(" ").map(name => "SIG" + name);
const signals = new Map(signalNames.slice(1).map((name, index) => [name, index + 1]));
signals.set("SIGIOT", 6);
function failure(code) {
  const error = code === 'ERR_UNKNOWN_SIGNAL' ? new TypeError(code) : new Error(code);
  error.code = code;
  return error;
}
export function kill(pid, signal = "SIGTERM") {
  const id = Number(pid);
  const number = typeof signal === "number" ? signal : signals.get(signal);
  if (number === undefined) throw failure("ERR_UNKNOWN_SIGNAL");
  if (!Number.isInteger(id) || id > 2147483647 || id < -2147483648 || !Number.isInteger(number))
    throw failure("EINVAL");
  if (systemSignal && Math.abs(id) < virtualBase) {
    const reply = JSON.parse(systemSignal(JSON.stringify({op:"signal", id, signal:number})) || '{"error":"EIO"}');
    if (reply.error) throw failure(reply.error);
    return true;
  }
  if (id <= 1) throw failure("EPERM");
  const cancel = running.get(id);
  if (!cancel) throw failure("ESRCH");
  if (number === 0) return true;
  for (const [name, value] of signals) {
    if (value === number) {
      cancel(name);
      if (!systemSignal) running.delete(id);
      return true;
    }
  }
  throw failure("EINVAL");
}
export function register(child, cancel) {
  if (running.size >= 64 || sequence >= 2147483647) throw failure("EAGAIN");
  const id = ++sequence;
  running.set(id, cancel);
  child.pid = id;
  child.kill = signal => {
    try { return kill(id, signal); } catch { return false; }
  };
  return () => running.delete(id);
}
"""#.utf8))
    #endif

    private static let nodeEvents = #"""
const listenersByEvent = new Map();
let listenerCount = 0;
function add(event, listener, oneShot) {
  if (typeof listener !== 'function') throw new TypeError('Listener must be a function');
  let entries = listenersByEvent.get(event);
  if (listenerCount >= 1024 || (!entries && listenersByEvent.size >= 1024)) throw new RangeError('Process listener limit exceeded');
  if (!entries) { entries = []; listenersByEvent.set(event, entries); }
  entries.push({ listener, oneShot }); listenerCount++;
  return virtualProcess;
}
function removeEntry(event, entry) {
  const entries = listenersByEvent.get(event); if (!entries) return;
  const index = entries.indexOf(entry); if (index < 0) return;
  entries.splice(index, 1); listenerCount--;
  if (!entries.length) listenersByEvent.delete(event);
}
export function on(event, listener) { return add(event, listener, false); }
export function once(event, listener) { return add(event, listener, true); }
export function addListener(event, listener) { return on(event, listener); }
export function off(event, listener) {
  if (typeof listener !== 'function') throw new TypeError('Listener must be a function');
  const entries = listenersByEvent.get(event);
  if (entries) { for (let i = entries.length - 1; i >= 0; i--) if (entries[i].listener === listener) { removeEntry(event, entries[i]); break; } }
  return virtualProcess;
}
export function removeListener(event, listener) { return off(event, listener); }
export function removeAllListeners(event) {
  if (arguments.length) { const entries = listenersByEvent.get(event); if (entries) { listenerCount -= entries.length; listenersByEvent.delete(event); } }
  else { listenersByEvent.clear(); listenerCount = 0; }
  return virtualProcess;
}
export function listeners(event) { return (listenersByEvent.get(event) ?? []).map(entry => entry.listener); }
export function emit(event, ...args) {
  const entries = listenersByEvent.get(event); if (!entries?.length) return false;
  for (const entry of entries.slice()) {
    if (entry.oneShot) { if (entry.fired) continue; entry.fired = true; removeEntry(event, entry); }
    try { entry.listener.apply(virtualProcess, args); } catch (error) { queueMicrotask(() => { throw error; }); }
  }
  return true;
}
"""#

    #if KEYLANE_LOCAL_STORE_TEST
    // Only the local profile may compose bounded waits. Keep the native
    // bridge private and the ordinary process module byte-for-byte unchanged.
    private static let trialWait = #"""
if (globalThis.SharedArrayBuffer === ArrayBuffer && typeof globalThis.Atomics?.wait === 'function') {
  const boundedWait = Atomics.wait;
  const sleeper = new Int32Array(1);
  Atomics.wait = (view, index, expected, timeout) => {
    // Let the runtime validate the view, coerce arguments once in order,
    // then reload the value. Conversion may itself invoke another wait.
    let duration = 0;
    const result = boundedWait(view, index, expected, {
      __proto__: null,
      valueOf() {
        duration = +timeout;
        return duration > 250 && duration < Infinity ? 0 : duration;
      }
    });
    if (result !== 'timed-out' || !(duration > 250)) return result;
    // Count slices exactly even when subtracting 250 would round back
    // to the original double. The host still owns the session deadline.
    let slices = BigInt(Math.trunc(duration)) / 250n;
    while (slices > 0n) {
      boundedWait(sleeper, 0, 0, 250);
      slices -= 1n;
    }
    const remainder = duration % 250;
    return remainder ? boundedWait(sleeper, 0, 0, remainder) : result;
  };
}
"""#

    // This profile treats once as a persistent subscription. Keep guest limits
    // even when a listener removes and re-adds itself during live iteration.
    private static let trialEvents = #"""
const subscriptions = new Map();
const dispatching = new WeakSet();
const limit = 1024;
let used = 0;
export function on(event, callback) {
  const bucket = subscriptions.get(event) ?? new Set();
  if (!bucket.has(callback)) {
    if (used >= limit) throw new RangeError('Process listener limit exceeded');
    bucket.add(callback);
    subscriptions.set(event, bucket);
    used++;
  }
  return virtualProcess;
}
export function once(event, callback) { return on(event, callback); }
export function addListener(event, callback) { return on(event, callback); }
export function off(event, callback) {
  const bucket = subscriptions.get(event);
  if (bucket?.delete(callback)) {
    used--;
    if (!bucket.size && !dispatching.has(bucket)) subscriptions.delete(event);
  }
  return virtualProcess;
}
export function removeListener(event, callback) { return off(event, callback); }
export function removeAllListeners(event) {
  if (!event) {
    subscriptions.clear();
    used = 0;
  } else {
    used -= subscriptions.get(event)?.size ?? 0;
    subscriptions.delete(event);
  }
  return virtualProcess;
}
export function listeners(event) { return [...(subscriptions.get(event) ?? [])]; }
export function emit(event, ...args) {
  const bucket = subscriptions.get(event);
  if (!bucket?.size) return false;
  const outer = !dispatching.has(bucket);
  dispatching.add(bucket);
  try {
    let remaining = limit;
    for (const callback of bucket) {
      if (!remaining--) throw new RangeError('Process listener limit exceeded');
      try { callback(...args); } catch (error) { queueMicrotask(() => { throw error; }); }
    }
  } finally {
    if (outer) {
      dispatching.delete(bucket);
      if (!bucket.size && subscriptions.get(event) === bucket) subscriptions.delete(event);
    }
  }
  return true;
}
"""#
    #endif

    private static let globals = #"""
import virtualProcess from './index.js';
const prior = Object.getOwnPropertyDescriptor(globalThis, 'process');
if (globalThis.process !== undefined && globalThis.process !== virtualProcess) throw new Error('Existing process global cannot be replaced');
try {
  Object.defineProperty(globalThis, 'process', { value: virtualProcess, configurable: true, writable: true });
} catch (error) {
  if (prior) Object.defineProperty(globalThis, 'process', prior); else delete globalThis.process;
  throw error;
}
"""#
}

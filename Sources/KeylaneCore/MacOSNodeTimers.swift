import Foundation

/// Bounded view and no-view timers; host authorization and lifecycle remain mandatory.
enum MacOSNodeTimers {
    static let root = MacOSExtensionBuild.timerAdapterRoot
    static let files: [MacOSExtensionBuild.File] = [
        .init(path: root + "/index.js", body: Data(timers.utf8)),
        .init(path: root + "/promises.js", body: Data(promises.utf8))
    ]
    static func stagedFiles(for commands: [MacOSReviewedRaycastCommand.Entry]) -> [MacOSExtensionBuild.File] {
        commands.contains { ($0.mode == .noView || $0.mode == .view) && $0.capabilities.contains(MacOSNoViewCapabilities.timers) } ? files : []
    }

    private static let timers = #"""

// The authorized runtime owns both the handle namespace and cancellation.
// Command imports may precede view bootstrap. Bind those wrappers only after
// the authorized view replaces React's temporary scheduler with guest timers.
let host = globalThis;
const pending = globalThis.__keylaneViewTimers === true;
if (pending) {
  host = Object.create(null);
  globalThis.__keylaneBindViewTimers = () => {
    if (host.setTimeout || typeof globalThis.setImmediate !== 'function') return;
    host = { setTimeout: globalThis.setTimeout, setInterval: globalThis.setInterval,
             setImmediate: globalThis.setImmediate, clearTimeout: globalThis.clearTimeout };
    Object.assign(globalThis, { setTimeout, clearTimeout, setInterval, clearInterval, setImmediate, clearImmediate });
  };
}
function invoke(name, args) {
  const fn = host[name];
  if (typeof fn !== 'function') throw new Error('Timers unavailable in this invocation');
  return fn(...args);
}
export const setTimeout = host.setTimeout ?? ((callback, delay, ...args) => invoke('setTimeout', [callback, delay, ...args]));
export const setInterval = host.setInterval ?? ((callback, delay, ...args) => invoke('setInterval', [callback, delay, ...args]));
export const setImmediate = host.setImmediate ?? ((callback, ...args) => invoke('setImmediate', [callback, ...args]));
export const clearTimeout = host.clearTimeout ?? (id => invoke('clearTimeout', [id]));
export const clearInterval = clearTimeout;
export const clearImmediate = clearTimeout;
export default { setTimeout, clearTimeout, setInterval, clearInterval, setImmediate, clearImmediate };
"""#
    private static let promises = #"""
import { setTimeout as schedule } from './index.js';
export const setTimeout = (ms, value) => new Promise(resolve => schedule(() => resolve(value), ms));
export default { setTimeout };
"""#
}

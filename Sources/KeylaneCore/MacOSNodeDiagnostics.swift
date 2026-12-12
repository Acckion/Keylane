import Foundation

/// Per-runtime in-memory diagnostic channels; no host data or network access.
enum MacOSNodeDiagnostics {
    static let root = "node_modules/@keylane/node-diagnostics"
    static let file = MacOSExtensionBuild.File(path: root + "/index.js", body: Data(source.utf8))
    private static let source = #"""
const registry = new Map();
export class Channel {
  constructor(name) { this.name = name; this.subscribers = []; }
  get hasSubscribers() { return this.subscribers.length !== 0; }
  subscribe(callback) { this.subscribers.push(callback); }
  unsubscribe(callback) {
    const index = this.subscribers.indexOf(callback);
    if (index < 0) return false;
    this.subscribers.splice(index, 1);
    return true;
  }
  publish(message) {
    const snapshot = this.subscribers.slice();
    for (const callback of snapshot) {
      try { callback(message, this.name); }
      catch (error) {
        // Host may provide a console; failure must not abort subsequent subscribers.
        try { globalThis.console?.error?.(error); } catch (_) {}
      }
    }
  }
  bindStore() {}
  unbindStore() { return false; }
  runStores(message, fn, thisArg, ...args) { this.publish(message); return Reflect.apply(fn, thisArg, args); }
}
export function channel(name) {
  if (!registry.has(name)) registry.set(name, new Channel(name));
  return registry.get(name);
}
export function hasSubscribers(name) { return registry.get(name)?.hasSubscribers ?? false; }
export function subscribe(name, callback) { return channel(name).subscribe(callback); }
export function unsubscribe(name, callback) { return registry.get(name)?.unsubscribe(callback) ?? false; }
export default Object.freeze({ Channel, channel, hasSubscribers, subscribe, unsubscribe });
"""#
}

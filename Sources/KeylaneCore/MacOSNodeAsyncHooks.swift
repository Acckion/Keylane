import Foundation

/// Synchronous async_hooks compatibility; the guest has no async context storage.
package enum MacOSNodeAsyncHooks {
    static let root = "node_modules/@keylane/node-async-hooks"
    package static let file = MacOSExtensionBuild.File(path: root + "/index.js", body: Data(source.utf8))
    private static let source = #"""
const synchronousContextID = 0;
export class AsyncResource {
  constructor(label) {
    this.type = label;
  }
  runInAsyncScope(callback, receiver, ...argumentsList) {
    return Reflect.apply(callback, receiver, argumentsList);
  }
  bind(callback, receiver = this) {
    return callback.bind(receiver);
  }
  asyncId() { return synchronousContextID; }
  triggerAsyncId() { return synchronousContextID; }
  emitDestroy() { return this; }
}
// Some packages use the wrapper even when no context tracking is available.
export class AsyncLocalStorage {
  run(_ignoredStore, callback) {
    return Reflect.apply(callback, undefined, []);
  }
  getStore() { return void 0; }
}
export default { AsyncResource, AsyncLocalStorage };
"""#
}

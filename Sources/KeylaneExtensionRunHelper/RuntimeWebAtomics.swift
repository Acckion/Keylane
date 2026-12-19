import Foundation
import JavaScriptCore

/// JavaScriptCore can expose Atomics even when a guest has no shared memory.
func installRuntimeWebAtomics(in context: JSContext) {
    let pause: @convention(block) (Double) -> Bool = { milliseconds in
        guard milliseconds.isFinite, milliseconds > 0, milliseconds <= 250 else { return false }
        // This blocks only the isolated guest process, never the Launcher.
        Thread.sleep(forTimeInterval: milliseconds / 1000)
        return true
    }
    let install = context.evaluateScript(#"""
    (pause => {
      const root = globalThis, operations = root.Atomics;
      if (root.SharedArrayBuffer !== undefined || typeof operations?.load !== 'function') return;
      const read = operations.load;
      const expectBigInt = typeof BigInt64Array === 'function' ? BigInt64Array : null;
      Object.defineProperty(root, 'SharedArrayBuffer', {
        value: ArrayBuffer, configurable: true, writable: true
      });
      operations.wait = function wait(view, index, expected, timeout) {
        const bigint = expectBigInt !== null && view instanceof expectBigInt;
        if (!bigint && !(view instanceof Int32Array)) {
          throw new TypeError('Expected an Int32Array or BigInt64Array');
        }
        const offset = Math.trunc(+index) || 0;
        read(view, offset); // Validate the actual view and offset before coercing the value.
        const comparison = bigint ? BigInt.asIntN(64, expected) : expected | 0;
        const delay = +timeout;
        if (read(view, offset) !== comparison) return 'not-equal';
        if (Number.isNaN(delay) || delay === Infinity) {
          throw new TypeError('An infinite wait is unavailable in this extension runtime');
        }
        if (delay > 0 && !pause(delay)) throw new RangeError('Wait exceeds the extension runtime limit');
        return 'timed-out';
      };
    })
    """#)
    install?.call(withArguments: [pause])
}

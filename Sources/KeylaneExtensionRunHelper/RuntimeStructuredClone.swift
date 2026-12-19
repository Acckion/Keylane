import JavaScriptCore

/// JSON projection only; this is not the complete web structured clone algorithm.
func installRuntimeStructuredClone(in context: JSContext) {
    context.evaluateScript(#"""
    if (typeof globalThis.structuredClone === 'undefined') {
      globalThis.structuredClone = function(value, options) {
        if (options != null && options.transfer !== undefined) {
          throw new TypeError('structuredClone transfer is not supported');
        }
        if (value === undefined) return undefined;
        const serialized = JSON.stringify(value);
        return JSON.parse(serialized);
      };
    }
    """#)
}

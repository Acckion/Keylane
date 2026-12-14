import Foundation
import JavaScriptCore

/// Installs bounded, host-free web helpers in an isolated extension context.
func installRuntimeWebPlatform(in context: JSContext, onUncaught: @escaping () -> Void) {
    installRuntimeConsole(in: context)
    installRuntimeTextEncoder(in: context)
    installRuntimeTextDecoder(in: context)
    installRuntimeWebEvents(in: context, onUncaught: onUncaught)
    installRuntimeWebAbort(in: context)
    installRuntimeStructuredClone(in: context)
    installRuntimeWebAtomics(in: context)
    installRuntimeWritableStream(in: context)
    let isDisturbed = installRuntimeReadableStream(in: context)
    installRuntimeTransformStream(in: context)
    let blobBytes = installRuntimeWebBlob(in: context)
    if let blobBytes, !blobBytes.isNull, !blobBytes.isUndefined,
       let encodeForm = installRuntimeWebFormData(in: context, blobBytes: blobBytes), !encodeForm.isUndefined {
        installRuntimeWebRequest(in: context, blobBytes: blobBytes, encodeForm: encodeForm)
        if let isDisturbed, !isDisturbed.isUndefined {
            installRuntimeWebResponse(in: context, isDisturbed: isDisturbed, blobBytes: blobBytes, encodeForm: encodeForm)
        }
    }
    installRuntimeWebGlobals(in: context, onUncaught: onUncaught)
    installRuntimeWebMessage(in: context)
    installRuntimeWasmPromises(in: context)
}

private func installRuntimeWebGlobals(in context: JSContext, onUncaught: @escaping () -> Void) {
    let report: @convention(block) () -> Void = { onUncaught() }
    let install = context.evaluateScript(#"""
    (report => {
      const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
      const limit = 1024 * 1024;
      const invalid = () => { throw new DOMException('Invalid character', 'InvalidCharacterError'); };
      const convert = value => { if (typeof value === 'symbol') throw new TypeError('Cannot convert a Symbol'); return String(value); };
      if (typeof globalThis.btoa === 'undefined') globalThis.btoa = function(value) {
        if (!arguments.length) throw new TypeError('Missing argument');
        const input = convert(value); if (input.length > limit) throw new RangeError('Base64 input limit exceeded');
        let output = '';
        for (let i = 0; i < input.length; i += 3) {
          const a = input.charCodeAt(i), b = i + 1 < input.length ? input.charCodeAt(i + 1) : 0, c = i + 2 < input.length ? input.charCodeAt(i + 2) : 0;
          if (a > 255 || b > 255 || c > 255) invalid();
          output += alphabet[a >> 2] + alphabet[((a & 3) << 4) | (b >> 4)] + (i + 1 < input.length ? alphabet[((b & 15) << 2) | (c >> 6)] : '=') + (i + 2 < input.length ? alphabet[c & 63] : '=');
        }
        return output;
      };
      if (typeof globalThis.atob === 'undefined') globalThis.atob = function(value) {
        if (!arguments.length) throw new TypeError('Missing argument');
        let input = convert(value); if (input.length > 2 * limit) throw new RangeError('Base64 input limit exceeded');
        input = input.replace(/[\t\n\f\r ]/g, '');
        if (input.length % 4 === 0) input = input.replace(/={1,2}$/, '');
        if (input.length % 4 === 1 || /[^A-Za-z0-9+/]/.test(input)) invalid();
        if (Math.floor(input.length * 3 / 4) > limit) throw new RangeError('Base64 input limit exceeded');
        let output = '', bits = 0, count = 0;
        for (let i = 0; i < input.length; i++) {
          bits = (bits << 6) | alphabet.indexOf(input[i]); count += 6;
          if (count >= 8) { count -= 8; output += String.fromCharCode((bits >> count) & 255); bits &= (1 << count) - 1; }
        }
        return output;
      };
      if (typeof globalThis.queueMicrotask === 'undefined') {
        const resolved = Promise.resolve();
        const then = Function.prototype.call.bind(Promise.prototype.then);
        globalThis.queueMicrotask = function(callback) {
          if (typeof callback !== 'function') throw new TypeError('Expected a function');
          then(resolved, () => { try { callback(); } catch (_) { report(); } });
        };
      }
    })
    """#)
    install?.call(withArguments: [report])
}

// JavaScriptCore's native promise methods require a run loop unavailable to isolated helpers.
private func installRuntimeWasmPromises(in context: JSContext) {
    #if KEYLANE_LOCAL_STORE_TEST
    let maxMiB = 16
    #else
    let maxMiB = 1
    #endif
    context.evaluateScript(#"""
    (() => {
      const wasm = globalThis.WebAssembly;
      if (!wasm || typeof wasm.Module !== 'function' || typeof wasm.Instance !== 'function') return;
      const Module = wasm.Module, Instance = wasm.Instance;
      const maxBytes = \#(maxMiB) * 1024 * 1024;
      // Streaming replies may expose arrays or iterable bytes instead of a buffer.
      // Consume them incrementally so a forged length cannot trigger a large allocation.
      function streamedSequence(value) {
        let bytes = new Bytes(256), count = 0;
        const iterator = value?.[Symbol.iterator];
        if (typeof iterator === 'function') {
          for (const byte of { [Symbol.iterator]: () => apply(iterator, value, []) }) {
            if (count === maxBytes) throw new RangeError('WebAssembly input limit exceeded');
            if (bytes.length === count) {
              const expanded = new Bytes(count * 2);
              expanded.set(bytes);
              bytes = expanded;
            }
            bytes[count++] = byte;
          }
        } else {
          if (iterator != null || value == null || typeof value !== 'object' || !('length' in value))
            throw new TypeError('Expected byte sequence');
          const size = Math.trunc(+value.length);
          if (size > maxBytes) throw new RangeError('WebAssembly input limit exceeded');
          bytes = new Bytes(size > 0 ? size : 0);
          for (; count < size; count++) bytes[count] = value[count];
        }
        return bytes.subarray(0, count);
      }
      const getter = prototype => Object.getOwnPropertyDescriptor(prototype, 'byteLength').get;
      const bufferLength = getter(ArrayBuffer.prototype);
      const typedArrayLength = getter(Object.getPrototypeOf(Uint8Array.prototype));
      const viewLength = getter(DataView.prototype);
      const isView = ArrayBuffer.isView;
      const apply = Reflect.apply;
      const Bytes = Uint8Array;
      function boundedBytes(value, streaming = false) {
        let dataView = false;
        let length;
        if (isView(value)) {
          try { length = apply(typedArrayLength, value, []); }
          catch (_) {
            length = apply(viewLength, value, []);
            dataView = true;
          }
        } else {
          try { length = apply(bufferLength, value, []); }
          catch (error) {
            if (!streaming || maxBytes === 1024 * 1024) throw error;
            return streamedSequence(value);
          }
        }
        if (length > maxBytes) throw new RangeError('WebAssembly input limit exceeded');
        if (!streaming) return value;
        // Convert typed arrays by element only after checking the original byte span.
        // Ordinary DataViews have no indexed elements. Ignore forged lengths and iterators.
        return dataView ? new Bytes(0) : new Bytes(value);
      }
      async function streamBytes(source) {
        const response = await source;
        const body = await response.arrayBuffer();
        return boundedBytes(body, true);
      }
      async function compile(bytes) {
        return new Module(boundedBytes(bytes));
      }
      async function instantiate(source, imports) {
        if (source instanceof Module) return new Instance(source, imports);
        const module = new Module(boundedBytes(source));
        return { module, instance: new Instance(module, imports) };
      }
      wasm.compile = compile;
      wasm.instantiate = instantiate;
      wasm.compileStreaming = async function(source) {
        return compile(await streamBytes(source));
      };
      wasm.instantiateStreaming = async function(source, imports) {
        return instantiate(await streamBytes(source), imports);
      };
    })()
    """#)
}

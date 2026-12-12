import Foundation
import JavaScriptCore

enum RuntimeStorageField {
    case cache, localStorage

    var seedName: String {
        switch self {
        case .cache: "cacheSnapshot"
        case .localStorage: "localStorageSnapshot"
        }
    }

    var updateName: String {
        switch self {
        case .cache: "updateCache"
        case .localStorage: "updateLocalStorage"
        }
    }
}

/// Wire only. The supervisor validates and commits the bounded snapshots.
func bindRuntimeStorage(_ field: RuntimeStorageField, seed: String, to api: JSValue,
                        record: @escaping (Data) -> Void) -> Bool {
    let limit = 32 * 1024
    guard seed.utf8.count <= limit else { return false }
    let update: @convention(block) (JSValue) -> Bool = { value in
        guard value.isString, let snapshot = value.toString(), snapshot.utf8.count <= limit else { return false }
        record(Data(snapshot.utf8))
        return true
    }
    api.setObject(seed, forKeyedSubscript: field.seedName as NSString)
    api.setObject(update, forKeyedSubscript: field.updateName as NSString)
    return true
}

func installRuntimeTextEncoder(in context: JSContext) {
    // JavaScriptCore has typed arrays but does not supply the web UTF-8 encoder.
    context.evaluateScript("""
        if (typeof globalThis.TextEncoder === "undefined") {
          function encodeUTF8(input, target) {
            let read = 0, written = 0;
            const bounded = target instanceof Uint8Array;
            const put = byte => { if (bounded) target[written++] = byte; else { target.push(byte); written++; } };
            for (const character of input) {
              let code = character.codePointAt(0);
              if (code >= 0xd800 && code <= 0xdfff) code = 0xfffd;
              const size = code < 0x80 ? 1 : code < 0x800 ? 2 : code < 0x10000 ? 3 : 4;
              if (bounded && written + size > target.length) break;
              if (size === 1) put(code);
              else if (size === 2) { put(0xc0 | (code >> 6)); put(0x80 | (code & 0x3f)); }
              else if (size === 3) { put(0xe0 | (code >> 12)); put(0x80 | ((code >> 6) & 0x3f)); put(0x80 | (code & 0x3f)); }
              else { put(0xf0 | (code >> 18)); put(0x80 | ((code >> 12) & 0x3f)); put(0x80 | ((code >> 6) & 0x3f)); put(0x80 | (code & 0x3f)); }
              read += character.length;
            }
            return { read, written };
          }
          globalThis.TextEncoder = class TextEncoder {
            get encoding() { return "utf-8"; }
            encode(input = "") {
              const bytes = [];
              encodeUTF8(String(input), bytes);
              return Uint8Array.from(bytes);
            }
            encodeInto(input, destination) {
              if (arguments.length < 2 || !(destination instanceof Uint8Array)) throw new TypeError("Expected a Uint8Array destination");
              return encodeUTF8(String(input), destination);
            }
          };
        }
        """)
}

/// Relative monotonic time for a single JS context; no host identity or wall clock is exposed.
func installRuntimeMonotonicClock(in context: JSContext) {
    let origin = DispatchTime.now().uptimeNanoseconds
    let elapsed: @convention(block) () -> Double = {
        let now = DispatchTime.now().uptimeNanoseconds
        return Double(now >= origin ? now - origin : 0)
    }
    context.setObject(elapsed, forKeyedSubscript: "__keylaneMonotonicNS" as NSString)
    context.evaluateScript("""
        Object.defineProperty(globalThis, '__keylaneMonotonicNS', { enumerable: false });
        if (typeof globalThis.performance === 'undefined') {
          const clock = globalThis.__keylaneMonotonicNS;
          globalThis.performance = Object.freeze({ now() { return Math.floor(clock() / 1000000); } });
        }
        """)
}

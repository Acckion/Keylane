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
          globalThis.TextEncoder = class TextEncoder {
            get encoding() { return "utf-8"; }
            encode(input = "") {
              const bytes = [];
              for (const character of String(input)) {
                let code = character.codePointAt(0);
                if (code >= 0xd800 && code <= 0xdfff) code = 0xfffd;
                if (code < 0x80) {
                  bytes.push(code);
                } else if (code < 0x800) {
                  bytes.push(0xc0 | (code >> 6), 0x80 | (code & 0x3f));
                } else if (code < 0x10000) {
                  bytes.push(0xe0 | (code >> 12), 0x80 | ((code >> 6) & 0x3f), 0x80 | (code & 0x3f));
                } else {
                  bytes.push(0xf0 | (code >> 18), 0x80 | ((code >> 12) & 0x3f),
                             0x80 | ((code >> 6) & 0x3f), 0x80 | (code & 0x3f));
                }
              }
              return Uint8Array.from(bytes);
            }
          };
        }
        """)
}

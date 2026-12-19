import Darwin
import Foundation
import JavaScriptCore

/// Operates on guest bytes only. No encoded or textual transformation depends on byte values.
func installRuntimeTimingSafeEqual(in api: JSValue) {
    let compare: @convention(block) (JSValue, JSValue) -> Int32 = { left, right in
        let limit = 256 * 1024
        // The JSC pointer is temporary. Copy the selected window before any next JSC call.
        func copy(_ value: JSValue) -> Data? {
            guard let context = value.context?.jsGlobalContextRef, let ref = value.jsValueRef,
                  JSValueGetTypedArrayType(context, ref, nil) == kJSTypedArrayTypeUint8Array,
                  let view = JSValueToObject(context, ref, nil) else { return nil }
            let length = JSObjectGetTypedArrayByteLength(context, view, nil)
            let offset = JSObjectGetTypedArrayByteOffset(context, view, nil)
            guard length >= 0, length <= limit, offset >= 0,
                  let buffer = JSObjectGetTypedArrayBuffer(context, view, nil) else { return nil }
            let capacity = JSObjectGetArrayBufferByteLength(context, buffer, nil)
            guard offset <= capacity, length <= capacity - offset else { return nil }
            if length == 0 { return Data() }
            guard let bytes = JSObjectGetTypedArrayBytesPtr(context, view, nil) else { return nil }
            return Data(bytes: bytes.advanced(by: offset), count: length)
        }
        guard let a = copy(left), let b = copy(right), a.count == b.count else { return -1 }
        if a.isEmpty { return 1 }
        let count = a.count
        return a.withUnsafeBytes { ap in
            b.withUnsafeBytes { bp in
                Darwin.timingsafe_bcmp(ap.baseAddress!, bp.baseAddress!, count) == 0 ? 1 : 0
            }
        }
    }
    api.setObject(compare, forKeyedSubscript: "timingSafeEqualBytes" as NSString)
}

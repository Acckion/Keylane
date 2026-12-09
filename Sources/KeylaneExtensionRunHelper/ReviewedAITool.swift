import Darwin
import Foundation
import JavaScriptCore

enum ReviewedAITool {
    static func run() throws -> Bool {
        var cpu = rlimit(rlim_cur: 4, rlim_max: 4)
        guard setrlimit(RLIMIT_CPU, &cpu) == 0 else { return false }
        alarm(6)
        let inputLimit = 384 * 1024
        var bytes = Data()
        while let chunk = try FileHandle.standardInput.read(upToCount: min(16 * 1024, inputLimit + 1 - bytes.count)),
              !chunk.isEmpty {
            bytes.append(chunk)
            guard bytes.count <= inputLimit else { return false }
        }
        guard let request = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              Set(request.keys).isSubset(of: ["source", "input", "phase"]),
              let source = request["source"] as? String, (1...256 * 1024).contains(source.utf8.count),
              let input = request["input"] as? [String: Any],
              let context = JSContext() else { return false }
        let phase = request["phase"] as? String
        guard request["phase"] == nil || phase == "confirmation" || phase == "approvedExecution" else { return false }
        let json = try JSONSerialization.data(withJSONObject: input)
        guard json.count <= 16 * 1024 else { return false }
        let literal = try JSONEncoder().encode(String(decoding: json, as: UTF8.self))
        context.isInspectable = false
        var failed = false
        context.exceptionHandler = { _, _ in failed = true }
        // Capture the Promise operation before evaluating guest code. Do not
        // call arbitrary thenables or expose native callbacks. JSC drains its
        // own microtasks at the API boundary, with no host event loop.
        let observePromise = context.evaluateScript(#"""
        (() => {
            const then = Promise.prototype.then;
            const apply = Reflect.apply;
            return promise => {
                let settled;
                try { apply(then, promise, [value => { settled = [value]; }, () => {}]); }
                catch { return null; }
                return () => settled;
            };
        })()
        """#)
        let encodeConfirmation = phase == "confirmation"
            ? context.evaluateScript("(() => { const encode = JSON.stringify; return value => encode(value); })()") : nil
        // No timers, filesystem, network, settings or desktop capabilities.
        guard let argument = context.evaluateScript("Object.freeze(JSON.parse(" + String(decoding: literal, as: UTF8.self) + "))"),
              let evaluated = context.evaluateScript(source), !failed,
              var result = compute(evaluated: evaluated, argument: argument, context: context, phase: phase), !failed else { return false }
        if result.isObject {
            guard let settled = observePromise?.call(withArguments: [result]), !failed else { return false }
            if !settled.isNull {
                guard let wrapper = settled.call(withArguments: []), wrapper.isArray,
                      let value = wrapper.atIndex(0), !failed else { return false }
                result = value
            }
        }
        let string: String
        if phase == "confirmation" {
            if result.isUndefined { string = "null" }
            else {
                guard result.isObject, !result.isArray, let encoded = encodeConfirmation?.call(withArguments: [result]),
                      !failed, encoded.isString, let text = encoded.toString(), text.utf8.count <= 8192,
                      (try JSONSerialization.jsonObject(with: Data(text.utf8))) is [String: Any] else { return false }
                string = text
            }
        } else {
            guard result.isString, let text = result.toString(), text.utf8.count <= 8192 else { return false }
            string = text
        }
        try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(["text": string]))
        return true
    }

    private static func compute(evaluated: JSValue, argument: JSValue, context: JSContext, phase: String?) -> JSValue? {
        // esbuild emits an IIFE with exactly this export object. Existing
        // synthetic raw-JS fixtures may evaluate directly to their function.
        let exports = context.objectForKeyedSubscript("__keylaneCommandExports")
        if let exports, !exports.isUndefined {
            guard exports.hasProperty("confirmation") == (phase != nil) else { return nil }
            if phase == "confirmation" { return exports.forProperty("confirmation")?.call(withArguments: [argument]) }
            return exports.forProperty("default")?.call(withArguments: [argument])
        }
        return phase == nil ? evaluated.call(withArguments: [argument]) : nil
    }
}

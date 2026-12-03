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
              Set(request.keys) == ["source", "input"],
              let source = request["source"] as? String, (1...256 * 1024).contains(source.utf8.count),
              let input = request["input"] as? [String: Any],
              let context = JSContext() else { return false }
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
                let text;
                const settled = () => text;
                apply(then, promise, [value => { if (typeof value === "string") text = value; }, () => {}]);
                return settled;
            };
        })()
        """#)
        // No timers, filesystem, network, settings or desktop capabilities.
        guard let argument = context.evaluateScript("Object.freeze(JSON.parse(" + String(decoding: literal, as: UTF8.self) + "))"),
              let evaluated = context.evaluateScript(source), !failed,
              let result = compute(evaluated: evaluated, argument: argument, context: context), !failed else { return false }
        let text: JSValue?
        if result.isString {
            text = result
        } else {
            guard result.isObject, let settled = observePromise?.call(withArguments: [result]), !failed else { return false }
            text = settled.call(withArguments: [])
        }
        guard !failed, let text, text.isString, let string = text.toString(), string.utf8.count <= 8192 else { return false }
        try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(["text": string]))
        return true
    }

    private static func compute(evaluated: JSValue, argument: JSValue, context: JSContext) -> JSValue? {
        // esbuild emits an IIFE with exactly this export object. Existing
        // synthetic raw-JS fixtures may evaluate directly to their function.
        let exports = context.objectForKeyedSubscript("__keylaneCommandExports")
        if let exports, !exports.isUndefined {
            if exports.hasProperty("confirmation") { return nil }
            return exports.forProperty("default")?.call(withArguments: [argument])
        }
        return evaluated.call(withArguments: [argument])
    }
}

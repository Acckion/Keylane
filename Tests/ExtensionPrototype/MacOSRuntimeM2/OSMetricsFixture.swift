import Foundation
import JavaScriptCore

// Compile together with RuntimeOSMetrics.swift. No host metrics are sampled.
@main
enum OSMetricsFixture {
    private final class Samples: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [String: Int] = [:]

        func next(_ name: String) -> Any? {
            lock.lock()
            defer { lock.unlock() }
            counts[name, default: 0] += 1
            let n = counts[name]!
            switch name {
            case "release": return "test-\(n)"
            case "totalmem": return n == 1 ? -1 : n
            case "loadavg": return [n, n, n]
            default: return n
            }
        }
    }

    static func main() {
        let samples = Samples()
        let provider = RuntimeOSMetricsProvider { samples.next($0) }
        let context = JSContext()!
        let api = JSValue(newObjectIn: context)!
        context.setObject(api, forKeyedSubscript: "api" as NSString)
        installRuntimeOSMetrics(in: api, allowed: false, provider: provider)
        precondition(api.forProperty("osMetrics").isUndefined)
        installRuntimeOSMetrics(in: api, allowed: true, provider: provider)
        let result = context.evaluateScript("""
            const get = key => JSON.parse(api.osMetrics(key))[0];
            get("release") === "test-1" && get("release") === "test-1" &&
            api.osMetrics("totalmem") == null && get("totalmem") === 2 && get("totalmem") === 2 &&
            get("uptime") === 1 && get("uptime") === 2 &&
            get("freemem") === 1 && get("freemem") === 2 &&
            get("loadavg")[0] === 1 && get("loadavg")[0] === 2 &&
            api.osMetrics("hostname") == null
            """)
        precondition(context.exception == nil && result?.toBool() == true)
        let other = JSValue(newObjectIn: context)!
        installRuntimeOSMetrics(in: other, allowed: true, provider: provider)
        context.setObject(other, forKeyedSubscript: "other" as NSString)
        precondition(context.evaluateScript("JSON.parse(other.osMetrics('release'))[0]").toString() == "test-2")
        print("PASS metrics authorization, validation, session scope and live readings")
    }
}

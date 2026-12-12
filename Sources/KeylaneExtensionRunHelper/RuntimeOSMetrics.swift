import Darwin
import Foundation
import JavaScriptCore

/// A provider is called only by the five reviewed methods after explicit authorization.
/// Tests can inject synthetic values without sampling this machine.
struct RuntimeOSMetricsProvider {
    let read: @Sendable (String) -> Any?
    static let host = Self { method in
        switch method {
        case "release": return ProcessInfo.processInfo.operatingSystemVersionString
        case "totalmem": return NSNumber(value: ProcessInfo.processInfo.physicalMemory)
        case "uptime": return NSNumber(value: ProcessInfo.processInfo.systemUptime)
        case "loadavg":
            var result = [Double](repeating: 0, count: 3)
            guard result.withUnsafeMutableBufferPointer({ getloadavg($0.baseAddress, Int32($0.count)) }) == 3 else { return nil }
            return result
        case "freemem":
            var snapshot = vm_statistics64_data_t()
            var words = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
            let hostPort = mach_host_self()
            defer { mach_port_deallocate(mach_task_self_, hostPort) }
            let status = withUnsafeMutableBytes(of: &snapshot) { raw in
                raw.withMemoryRebound(to: integer_t.self) { wordsBuffer in
                    host_statistics64(hostPort, HOST_VM_INFO64, wordsBuffer.baseAddress, &words)
                }
            }
            guard status == KERN_SUCCESS else { return nil }
            return NSNumber(value: Double(snapshot.free_count) * Double(getpagesize()))
        default: return nil
        }
    }
}

func installRuntimeOSMetrics(in api: JSValue, allowed: Bool, provider: RuntimeOSMetricsProvider = .host) {
    guard allowed else { return }
    // Keep immutable boot values local to this authorized JS context.
    // Sample lazily and cache only successfully validated responses.
    var bootValues: [String: String] = [:]
    let read: @convention(block) (String) -> String? = { method in
        if let cached = bootValues[method] { return cached }
        guard ["release", "totalmem", "freemem", "uptime", "loadavg"].contains(method),
              let value = provider.read(method) else { return nil }
        switch method {
        case "release":
            guard let value = value as? String, value.utf8.count <= 256,
                  !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        case "loadavg":
            guard let values = value as? [NSNumber], values.count == 3,
                  values.allSatisfy({ CFGetTypeID($0) != CFBooleanGetTypeID() && $0.doubleValue.isFinite && $0.doubleValue >= 0 }) else { return nil }
        default:
            guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
                  value.doubleValue.isFinite, value.doubleValue >= 0,
                  value.doubleValue <= 9_007_199_254_740_991,
                  (method == "uptime" || value.doubleValue.rounded(.towardZero) == value.doubleValue) else { return nil }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: [value]), data.count <= 1024,
              let text = String(data: data, encoding: .utf8) else { return nil }
        if method == "release" || method == "totalmem" { bootValues[method] = text }
        return text
    }
    api.setObject(read, forKeyedSubscript: "osMetrics" as NSString)
}

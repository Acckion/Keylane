import Darwin
import Foundation

enum RuntimeSystemStats {
    static func cpus() -> [[String: Any]]? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var cores: natural_t = 0
        var words: mach_msg_type_number_t = 0
        var data: processor_info_array_t?
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cores, &data, &words) == KERN_SUCCESS,
              let data else { return nil }
        defer {
            let size = UInt(words) * UInt(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, UInt(bitPattern: data), size)
        }
        let width = Int(CPU_STATE_MAX)
        guard (1...512).contains(cores), Int(words) == width * Int(cores) else { return nil }
        let counters = [("idle", CPU_STATE_IDLE), ("sys", CPU_STATE_SYSTEM),
                        ("nice", CPU_STATE_NICE), ("user", CPU_STATE_USER)]
        var result = [[String: Any]]()
        for start in stride(from: 0, to: Int(words), by: width) {
            var times = ["irq": 0.0]
            for (key, index) in counters {
                let ticks = UInt32(bitPattern: data[start + Int(index)])
                times[key] = Double(ticks) * 1000 / Double(CLK_TCK)
            }
            result.append(["times": times, "speed": 0, "model": "Apple Silicon"])
        }
        return result
    }

    static func networkInterfaces() -> [[String: Any]]? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return nil }
        guard let head else { return [] }
        defer { freeifaddrs(head) }
        var rows = [[String: Any]]()
        var cursor: UnsafeMutablePointer<ifaddrs>? = head
        let required = UInt32(IFF_RUNNING | IFF_UP)
        var remaining = 4096
        while let current = cursor {
            guard remaining > 0 else { return nil }
            remaining -= 1
            let item = current.pointee
            cursor = item.ifa_next
            guard item.ifa_flags & required == required, let socket = item.ifa_addr else { continue }
            let family = Int32(socket.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            let v6 = family == AF_INET6
            guard rows.count < 512, let name = item.ifa_name,
                  strnlen(name, Int(IFNAMSIZ)) < Int(IFNAMSIZ),
                  let label = String(validatingCString: name), !label.isEmpty,
                  Int(socket.pointee.sa_len) >= (v6 ? MemoryLayout<sockaddr_in6>.size : MemoryLayout<sockaddr_in>.size)
            else { return nil }

            let ip = octets(socket, v6: v6)
            let mask = octets(item.ifa_netmask, v6: v6)
            guard let address = format(ip, family), let netmask = format(mask, family) else { return nil }
            var row: [String: Any] = [
                "name": label, "family": v6 ? "IPv6" : "IPv4",
                "address": address, "netmask": netmask, "cidr": NSNull(),
                "internal": item.ifa_flags & UInt32(IFF_LOOPBACK) != 0,
                "mac": "00:00:00:00:00:00"
            ]
            if let bits = prefix(mask) { row["cidr"] = "\(address)/\(bits)" }
            if v6 { row["scopeid"] = UnsafeRawPointer(socket).loadUnaligned(as: sockaddr_in6.self).sin6_scope_id }
            rows.append(row)
        }
        return rows
    }

    // Darwin can omit trailing zero bytes from a network mask.
    private static func octets(_ socket: UnsafePointer<sockaddr>?, v6: Bool) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: v6 ? 16 : 4)
        guard let socket else { return bytes }
        let offset = v6 ? MemoryLayout<sockaddr_in6>.offset(of: \.sin6_addr)!
                        : MemoryLayout<sockaddr_in>.offset(of: \.sin_addr)!
        let count = min(bytes.count, Int(socket.pointee.sa_len) - offset)
        if count > 0 {
            let source = UnsafeRawPointer(socket).advanced(by: offset)
            bytes.withUnsafeMutableBytes { $0.copyMemory(from: UnsafeRawBufferPointer(start: source, count: count)) }
        }
        return bytes
    }

    private static func format(_ bytes: [UInt8], _ family: Int32) -> String? {
        var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(family, bytes, &text, socklen_t(INET6_ADDRSTRLEN)) != nil else { return nil }
        return text.withUnsafeBufferPointer { String(validatingCString: $0.baseAddress!) }
    }

    private static func prefix(_ bytes: [UInt8]) -> Int? {
        var count = 0
        var ended = false
        for byte in bytes {
            let leading = (~byte).leadingZeroBitCount
            guard leading == byte.nonzeroBitCount, !ended || byte == 0 else { return nil }
            count += leading
            ended = leading < 8
        }
        return count
    }
}

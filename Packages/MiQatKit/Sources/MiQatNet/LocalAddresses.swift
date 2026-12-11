import Darwin
import Foundation
import MiQatCore

public enum LocalAddresses {
    /// Addresses other Macs could use to reach this one: private IPv4 on the LAN and global IPv6.
    public static func endpoints(port: UInt16) -> [Endpoint] {
        var result: [Endpoint] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }

        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, let addr = ptr.pointee.ifa_addr else { continue }
            let family = Int32(addr.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }

            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &buffer, socklen_t(buffer.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let host = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)

            if family == AF_INET {
                guard !host.hasPrefix("169.254.") else { continue }
                result.append(Endpoint(host: host, port: port, kind: .lan))
            } else if host.hasPrefix("2") || host.hasPrefix("3") {
                // Global unicast IPv6 (2000::/3); skips link-local and unique-local addresses.
                result.append(Endpoint(host: host, port: port, kind: .ipv6))
            }
        }
        var seen = Set<String>()
        return result.filter { seen.insert($0.host).inserted }
    }
}

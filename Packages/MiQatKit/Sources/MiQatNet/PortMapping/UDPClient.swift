import Darwin
import Foundation

/// Minimal blocking UDP request/response over BSD sockets, run off the caller's thread.
enum UDPClient {
    enum Failure: Error { case socket, send, timeout }

    /// Sends `payload` to `host:port` and returns the first datagram received before `timeout`.
    static func exchange(host: String, port: UInt16, payload: Data, timeout: TimeInterval) async throws -> Data {
        try await Task.detached {
            let replies = try exchangeBlocking(host: host, port: port, payload: payload, timeout: timeout,
                                               multicastTTL: nil)
            guard let first = replies.first else { throw Failure.timeout }
            return first
        }.value
    }

    /// Sends to a multicast group and collects every reply until `timeout`.
    static func multicast(group: String, port: UInt16, payload: Data, timeout: TimeInterval) async throws -> [Data] {
        try await Task.detached {
            try exchangeBlocking(host: group, port: port, payload: payload, timeout: timeout,
                                 multicastTTL: 2, collectAll: true)
        }.value
    }

    private static func exchangeBlocking(host: String, port: UInt16, payload: Data, timeout: TimeInterval,
                                         multicastTTL: UInt8?, collectAll: Bool = false) throws -> [Data] {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw Failure.socket }
        defer { close(fd) }

        var tv = timeval(tv_sec: 0, tv_usec: 250_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        if var ttl = multicastTTL {
            setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<UInt8>.size))
        }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { throw Failure.send }

        let sent = payload.withUnsafeBytes { bytes in
            withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        guard sent == payload.count else { throw Failure.send }

        var replies: [Data] = []
        let deadline = Date().addingTimeInterval(timeout)
        var buffer = [UInt8](repeating: 0, count: 4096)
        while Date() < deadline {
            let n = recv(fd, &buffer, buffer.count, 0)
            if n > 0 {
                replies.append(Data(buffer[0..<n]))
                if !collectAll { break }
            }
        }
        return replies
    }
}

import Foundation

/// NAT-PMP (RFC 6886) and PCP (RFC 6887) message encoding and decoding.
public enum NATPMP {
    public static let serverPort: UInt16 = 5351

    public struct Mapping: Equatable, Sendable {
        public let externalAddress: String?
        public let internalPort: UInt16
        public let externalPort: UInt16
        public let lifetime: UInt32
    }

    public enum Failure: Error, Equatable {
        case malformed
        case resultCode(Int)
    }

    // MARK: NAT-PMP

    static func externalAddressRequest() -> Data { Data([0, 0]) }

    static func parseExternalAddress(_ data: Data) throws -> String {
        let b = [UInt8](data)
        guard b.count >= 12, b[0] == 0, b[1] == 128 else { throw Failure.malformed }
        let result = Int(b[2]) << 8 | Int(b[3])
        guard result == 0 else { throw Failure.resultCode(result) }
        return "\(b[8]).\(b[9]).\(b[10]).\(b[11])"
    }

    static func mapTCPRequest(internalPort: UInt16, externalPort: UInt16, lifetime: UInt32) -> Data {
        var d = Data([0, 2, 0, 0])
        d.append(contentsOf: internalPort.bigEndianBytes)
        d.append(contentsOf: externalPort.bigEndianBytes)
        d.append(contentsOf: lifetime.bigEndianBytes)
        return d
    }

    static func parseMapResponse(_ data: Data) throws -> Mapping {
        let b = [UInt8](data)
        guard b.count >= 16, b[0] == 0, b[1] == 130 else { throw Failure.malformed }
        let result = Int(b[2]) << 8 | Int(b[3])
        guard result == 0 else { throw Failure.resultCode(result) }
        return Mapping(
            externalAddress: nil,
            internalPort: UInt16(b[8]) << 8 | UInt16(b[9]),
            externalPort: UInt16(b[10]) << 8 | UInt16(b[11]),
            lifetime: UInt32(b[12]) << 24 | UInt32(b[13]) << 16 | UInt32(b[14]) << 8 | UInt32(b[15])
        )
    }

    // MARK: PCP

    /// PCP MAP request for TCP. `clientIPv4` is this Mac's LAN address; `nonce` is 12 random bytes.
    static func pcpMapRequest(clientIPv4: String, internalPort: UInt16, externalPort: UInt16,
                              lifetime: UInt32, nonce: Data) -> Data {
        var d = Data([2, 1, 0, 0])
        d.append(contentsOf: lifetime.bigEndianBytes)
        d.append(ipv4Mapped(clientIPv4))
        d.append(nonce.prefix(12))
        d.append(contentsOf: [6, 0, 0, 0]) // TCP
        d.append(contentsOf: internalPort.bigEndianBytes)
        d.append(contentsOf: externalPort.bigEndianBytes)
        d.append(ipv4Mapped("0.0.0.0"))
        return d
    }

    static func parsePCPMapResponse(_ data: Data, nonce: Data) throws -> Mapping {
        let b = [UInt8](data)
        guard b.count >= 60, b[0] == 2, b[1] == 0x81 else { throw Failure.malformed }
        guard b[3] == 0 else { throw Failure.resultCode(Int(b[3])) }
        guard Data(b[24..<36]) == nonce.prefix(12) else { throw Failure.malformed }
        let lifetime = UInt32(b[4]) << 24 | UInt32(b[5]) << 16 | UInt32(b[6]) << 8 | UInt32(b[7])
        let address = b[44..<60]
        let isMapped = address.prefix(10).allSatisfy { $0 == 0 } && address.dropFirst(10).prefix(2).allSatisfy { $0 == 0xff }
        let ext = isMapped ? "\(b[56]).\(b[57]).\(b[58]).\(b[59])" : nil
        return Mapping(
            externalAddress: ext,
            internalPort: UInt16(b[40]) << 8 | UInt16(b[41]),
            externalPort: UInt16(b[42]) << 8 | UInt16(b[43]),
            lifetime: lifetime
        )
    }

    static func ipv4Mapped(_ ipv4: String) -> Data {
        var d = Data(repeating: 0, count: 10)
        d.append(contentsOf: [0xff, 0xff])
        let parts = ipv4.split(separator: ".").compactMap { UInt8($0) }
        d.append(contentsOf: parts.count == 4 ? parts : [0, 0, 0, 0])
        return d
    }
}

extension UInt16 {
    var bigEndianBytes: [UInt8] { [UInt8(self >> 8), UInt8(self & 0xff)] }
}

extension UInt32 {
    var bigEndianBytes: [UInt8] {
        [UInt8(self >> 24), UInt8((self >> 16) & 0xff), UInt8((self >> 8) & 0xff), UInt8(self & 0xff)]
    }
}

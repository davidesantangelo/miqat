import Foundation
import MiQatCore
import SystemConfiguration

/// What the router told us about reachability from the internet.
public struct Reachability: Equatable, Sendable {
    public enum Method: String, Sendable { case pcp = "PCP", natPMP = "NAT-PMP", upnp = "UPnP" }

    public var externalAddress: String?
    public var externalPort: UInt16?
    public var method: Method?
    /// The router's own WAN address is private or in 100.64.0.0/10: the ISP adds another NAT.
    public var behindCarrierNAT: Bool
    public var hasGlobalIPv6: Bool

    public init(externalAddress: String? = nil, externalPort: UInt16? = nil, method: Method? = nil,
                behindCarrierNAT: Bool = false, hasGlobalIPv6: Bool = false) {
        self.externalAddress = externalAddress
        self.externalPort = externalPort
        self.method = method
        self.behindCarrierNAT = behindCarrierNAT
        self.hasGlobalIPv6 = hasGlobalIPv6
    }

    /// The public IPv4 endpoint, when a mapping exists and is not behind carrier-grade NAT.
    public var publicEndpoint: Endpoint? {
        guard let externalAddress, let externalPort, !behindCarrierNAT else { return nil }
        return Endpoint(host: externalAddress, port: externalPort, kind: .ipv4Mapped)
    }

    /// True when a contact on another network can likely reach this Mac.
    public var reachableFromInternet: Bool { publicEndpoint != nil || hasGlobalIPv6 }

    /// 100.64.0.0/10 (RFC 6598) or RFC 1918 private ranges.
    public static func isCarrierOrPrivate(_ ipv4: String) -> Bool {
        let p = ipv4.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4 else { return false }
        return p[0] == 10
            || (p[0] == 172 && (16...31).contains(p[1]))
            || (p[0] == 192 && p[1] == 168)
            || (p[0] == 100 && (64...127).contains(p[1]))
    }
}

/// Opens the listening port on the home router: PCP, then NAT-PMP, then UPnP IGD.
public final class RouterPortMapper: Sendable {
    public static let lifetime: UInt32 = 3600

    public init() {}

    /// The default IPv4 gateway and this Mac's primary LAN address, from SystemConfiguration.
    static func gatewayAndLocalAddress() -> (gateway: String, local: String)? {
        guard let store = SCDynamicStoreCreate(nil, "MiQat" as CFString, nil, nil),
              let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
              let router = global["Router"] as? String,
              let interface = global["PrimaryInterface"] as? String,
              let ipv4 = SCDynamicStoreCopyValue(store, "State:/Network/Interface/\(interface)/IPv4" as CFString)
                as? [String: Any],
              let addresses = ipv4["Addresses"] as? [String],
              let local = addresses.first
        else { return nil }
        return (router, local)
    }

    /// Maps `port` (same number outside and inside) and reports what was learned.
    public func map(port: UInt16) async -> Reachability {
        var result = Reachability()
        result.hasGlobalIPv6 = LocalAddresses.endpoints(port: port).contains { $0.kind == .ipv6 }
        guard let network = Self.gatewayAndLocalAddress() else { return result }
        let gateway = network.gateway, local = network.local

        // PCP
        let nonce = Data((0..<12).map { _ in UInt8.random(in: 0...255) })
        if let reply = try? await UDPClient.exchange(
            host: gateway, port: NATPMP.serverPort,
            payload: NATPMP.pcpMapRequest(clientIPv4: local, internalPort: port, externalPort: port,
                                          lifetime: Self.lifetime, nonce: nonce),
            timeout: 1.5),
           let mapping = try? NATPMP.parsePCPMapResponse(reply, nonce: nonce) {
            return finish(result, address: mapping.externalAddress, port: mapping.externalPort, method: .pcp)
        }

        // NAT-PMP
        if let reply = try? await UDPClient.exchange(
            host: gateway, port: NATPMP.serverPort,
            payload: NATPMP.mapTCPRequest(internalPort: port, externalPort: port, lifetime: Self.lifetime),
            timeout: 1.5),
           let mapping = try? NATPMP.parseMapResponse(reply) {
            let addressReply = try? await UDPClient.exchange(host: gateway, port: NATPMP.serverPort,
                                                             payload: NATPMP.externalAddressRequest(), timeout: 1.5)
            let address = addressReply.flatMap { try? NATPMP.parseExternalAddress($0) }
            return finish(result, address: address, port: mapping.externalPort, method: .natPMP)
        }

        // UPnP IGD
        if let service = await UPnP.discover() {
            let added = try? await UPnP.call(service, action: "AddPortMapping",
                                             arguments: UPnP.addPortMappingArguments(internalClient: local, port: port,
                                                                                     lifetime: Self.lifetime))
            if added != nil {
                let reply = try? await UPnP.call(service, action: "GetExternalIPAddress", arguments: [])
                let address = reply.flatMap { UPnP.tag("NewExternalIPAddress", in: $0) }
                return finish(result, address: address, port: port, method: .upnp)
            }
        }
        return result
    }

    private func finish(_ base: Reachability, address: String?, port: UInt16, method: Reachability.Method) -> Reachability {
        var result = base
        result.externalAddress = address
        result.externalPort = port
        result.method = method
        result.behindCarrierNAT = address.map(Reachability.isCarrierOrPrivate) ?? false
        return result
    }
}

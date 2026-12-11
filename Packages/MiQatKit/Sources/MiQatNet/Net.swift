import Foundation
import MiQatCore

public enum MiQatNet {
    /// Bonjour service type; must match NSBonjourServices in the app's Info.plist.
    public static let bonjourServiceType = "_miqat._tcp"

    /// TXT record key carrying the base64url identity key.
    public static let identityTXTKey = "id"

    /// Dynamic port range from which the listening port is picked once and kept.
    public static let portRange: ClosedRange<UInt16> = 49152...65535
}

/// Opens a port on the home router (PCP, NAT-PMP, UPnP). Implemented in M4.
public protocol PortMapper: Sendable {
    func map(port: UInt16) async throws -> Endpoint
    func unmap(port: UInt16) async
}

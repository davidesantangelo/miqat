import Foundation
import MiQatCore

public enum MiQatNet {
    /// Bonjour service type; must match NSBonjourServices in the app's Info.plist.
    public static let bonjourServiceType = "_miqat._tcp"

    /// TXT record key carrying the base64url identity key.
    public static let identityTXTKey = "id"
    /// TXT record key carrying the base64url device key, so my other Macs can tell themselves apart.
    public static let deviceTXTKey = "d"

    /// Dynamic port range from which the listening port is picked once and kept.
    public static let portRange: ClosedRange<UInt16> = 49152...65535
}

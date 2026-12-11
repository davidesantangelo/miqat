import Foundation

/// A short-lived X25519 key that a device publishes, signed by its identity, so that envelopes
/// left with a postino are sealed to a key that is deleted after a few weeks. Stealing the Mac
/// later doesn't open envelopes sealed before the key was thrown away.
/// Signing and checking live in MiQatCrypto.
public struct SignedPrekey: Codable, Sendable, Hashable {
    public static let rotation: TimeInterval = 7 * 24 * 3600
    /// How long a private prekey is kept: longer than a rotation plus an envelope's lifetime.
    public static let retention: TimeInterval = 21 * 24 * 3600

    public let deviceKey: Data
    public let publicKey: Data
    public let created: Date
    public let signature: Data

    public init(deviceKey: Data, publicKey: Data, created: Date, signature: Data) {
        self.deviceKey = deviceKey
        self.publicKey = publicKey
        self.created = created
        self.signature = signature
    }

    /// Worth sealing to: its private half outlives any envelope sealed to it now.
    public func isUsable(now: Date = .now) -> Bool {
        now.timeIntervalSince(created) < Self.retention - 8 * 24 * 3600
    }
}

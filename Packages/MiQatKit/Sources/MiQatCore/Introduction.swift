import Foundation

/// Proof that whoever opens a channel was given one of my invites. Only strangers need it:
/// a Mac whose identity is already a contact is let in on its handshake alone.
/// The token is a MAC over the invite's nonce and expiry with a key derived from my identity,
/// so my Macs check it without remembering the invites they made, and it stops working when
/// the invite expires. Making and checking it live in MiQatCrypto.
public struct Introduction: Codable, Sendable, Hashable {
    public let nonce: Data
    public let expires: Date
    public let token: Data

    public init(nonce: Data, expires: Date, token: Data) {
        self.nonce = nonce
        self.expires = expires
        self.token = token
    }
}

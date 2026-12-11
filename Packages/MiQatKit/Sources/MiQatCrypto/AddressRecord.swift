import CryptoKit
import Foundation
import MiQatCore

/// Where an identity can be reached now, signed by that identity.
/// Contacts accept a record only if the signature checks out and its sequence is newer.
public struct AddressRecord: Codable, Sendable, Equatable {
    public let identityKey: Data
    public let endpoints: [Endpoint]
    public let sequence: UInt64
    public let signature: Data

    struct Signed: Codable {
        let domain: String
        let identityKey: Data
        let endpoints: [Endpoint]
        let sequence: UInt64
    }

    static func signedBytes(identityKey: Data, endpoints: [Endpoint], sequence: UInt64) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(Signed(domain: "miqat-address-v1", identityKey: identityKey,
                                         endpoints: endpoints, sequence: sequence))
    }

    /// The sequence defaults to milliseconds since 1970, so a newer record always wins.
    public static func create(identity: Identity, endpoints: [Endpoint],
                              sequence: UInt64 = UInt64(Date().timeIntervalSince1970 * 1000)) throws -> AddressRecord {
        let key = identity.publicKey.rawValue
        let bytes = try signedBytes(identityKey: key, endpoints: endpoints, sequence: sequence)
        return AddressRecord(identityKey: key, endpoints: endpoints, sequence: sequence,
                             signature: try identity.signingKey.signature(for: bytes))
    }

    public func isValid(for identity: IdentityKey) -> Bool {
        guard identityKey == identity.rawValue,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: identityKey),
              let bytes = try? Self.signedBytes(identityKey: identityKey, endpoints: endpoints, sequence: sequence)
        else { return false }
        return key.isValidSignature(signature, for: bytes)
    }
}

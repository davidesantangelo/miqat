import CryptoKit
import Foundation
import MiQatCore

/// The secret the user writes down at account creation. 256 random bits.
/// Encoding as 24 BIP-39 words is added in M1 (it needs the 2048-word list).
public struct RecoverySeed: Sendable, Equatable {
    public let bytes: Data

    public init(bytes: Data) throws {
        guard bytes.count == 32 else { throw IdentityError.invalidSeedLength }
        self.bytes = bytes
    }

    public static func generate() -> RecoverySeed {
        let key = SymmetricKey(size: .bits256)
        let data = key.withUnsafeBytes { Data($0) }
        return try! RecoverySeed(bytes: data)
    }
}

public enum IdentityError: Error, Equatable {
    case invalidSeedLength
}

/// The user's long-term identity, derived deterministically from the recovery seed,
/// so the same seed restores the same identity on any Mac.
public struct Identity: Sendable {
    static let derivationLabel = Data("miqat-identity-v1".utf8)

    public let signingKey: Curve25519.Signing.PrivateKey

    public init(seed: RecoverySeed) throws {
        let derived = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: seed.bytes),
            info: Self.derivationLabel,
            outputByteCount: 32
        )
        let raw = derived.withUnsafeBytes { Data($0) }
        self.signingKey = try Curve25519.Signing.PrivateKey(rawRepresentation: raw)
    }

    public var publicKey: IdentityKey {
        IdentityKey(rawValue: signingKey.publicKey.rawRepresentation)
    }

    public var fingerprint: String { Fingerprint.format(publicKey) }
}

public enum Fingerprint {
    /// 12 groups of 5 digits derived from SHA-256 of the identity key,
    /// for comparing in person or over the phone.
    public static func format(_ key: IdentityKey) -> String {
        let digest = Array(SHA256.hash(data: key.rawValue))
        var groups: [String] = []
        for i in 0..<12 {
            // Take 2 bytes + a third shared byte per group; reduce mod 100000.
            let a = UInt32(digest[(i * 2) % digest.count])
            let b = UInt32(digest[(i * 2 + 1) % digest.count])
            let c = UInt32(digest[(24 + i) % digest.count])
            let n = ((a << 16) | (b << 8) | c) % 100_000
            groups.append(String(format: "%05u", n))
        }
        return groups.joined(separator: " ")
    }
}

/// Per-Mac key used as the static key in Noise and as recipient of sealed messages.
public struct DeviceKey: Sendable {
    public let agreementKey: Curve25519.KeyAgreement.PrivateKey

    public init(agreementKey: Curve25519.KeyAgreement.PrivateKey = .init()) {
        self.agreementKey = agreementKey
    }

    /// The identity's signature over this device's public key.
    public func certificate(signedBy identity: Identity) throws -> Data {
        try identity.signingKey.signature(for: agreementKey.publicKey.rawRepresentation)
    }

    public static func verify(devicePublicKey: Data, certificate: Data, identity: IdentityKey) -> Bool {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: identity.rawValue) else { return false }
        return key.isValidSignature(certificate, for: devicePublicKey)
    }
}

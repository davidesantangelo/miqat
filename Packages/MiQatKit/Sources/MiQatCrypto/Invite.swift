import CryptoKit
import Foundation
import MiQatCore

public enum InviteError: Error, Equatable {
    case malformed
    case unsupportedVersion(Int)
    case badSignature
    case badDeviceCertificate
    case expired
}

/// What an invite says about its sender. Signed with the sender's identity key.
public struct InvitePayload: Codable, Sendable, Equatable {
    public var version: Int
    public var identityKey: Data
    public var deviceKey: Data
    public var deviceCertificate: Data
    public var displayName: String
    public var endpoints: [Endpoint]
    public var expiresAt: Date
    public var nonce: Data
    /// Lets the holder be accepted as a new contact while the invite is valid (see `Introduction`).
    public var introductionToken: Data?
}

/// A signed invite, shared as `miqat://invite/<payload>.<signature>` or as a QR code.
/// The exact payload bytes are signed and carried, so verification never depends on re-encoding.
public struct Invite: Sendable, Equatable {
    public static let currentVersion = 1
    public static let defaultLifetime: TimeInterval = 7 * 24 * 3600
    static let prefix = "miqat://invite/"

    public let payload: InvitePayload
    let payloadBytes: Data
    let signature: Data

    public static func create(
        identity: Identity,
        device: DeviceKey,
        displayName: String,
        endpoints: [Endpoint] = [],
        lifetime: TimeInterval = defaultLifetime,
        now: Date = .now
    ) throws -> Invite {
        let expiresAt = Date(timeIntervalSince1970: (now.timeIntervalSince1970 + lifetime).rounded())
        let nonce = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let payload = InvitePayload(
            version: currentVersion,
            identityKey: identity.publicKey.rawValue,
            deviceKey: device.agreementKey.publicKey.rawRepresentation,
            deviceCertificate: try device.certificate(signedBy: identity),
            displayName: displayName,
            endpoints: endpoints,
            expiresAt: expiresAt,
            nonce: nonce,
            introductionToken: Introduction.create(identity: identity, nonce: nonce, expires: expiresAt).token
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .secondsSince1970
        let bytes = try encoder.encode(payload)
        let signature = try identity.signingKey.signature(for: bytes)
        return Invite(payload: payload, payloadBytes: bytes, signature: signature)
    }

    /// The shareable link.
    public var link: String {
        Self.prefix + payloadBytes.base64URLEncoded + "." + signature.base64URLEncoded
    }

    /// Parses and verifies a link or a bare `<payload>.<signature>` string.
    public static func parse(_ text: String, now: Date = .now) throws -> Invite {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix(prefix) { body.removeFirst(prefix.count) }
        let parts = body.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let bytes = Data(base64URLEncoded: String(parts[0])),
              let signature = Data(base64URLEncoded: String(parts[1]))
        else { throw InviteError.malformed }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let payload = try? decoder.decode(InvitePayload.self, from: bytes) else { throw InviteError.malformed }
        guard payload.version == currentVersion else { throw InviteError.unsupportedVersion(payload.version) }

        guard payload.identityKey.count == 32,
              let signer = try? Curve25519.Signing.PublicKey(rawRepresentation: payload.identityKey),
              signer.isValidSignature(signature, for: bytes)
        else { throw InviteError.badSignature }

        guard DeviceKey.verify(
            devicePublicKey: payload.deviceKey,
            certificate: payload.deviceCertificate,
            identity: IdentityKey(rawValue: payload.identityKey)
        ) else { throw InviteError.badDeviceCertificate }

        guard payload.expiresAt > now else { throw InviteError.expired }
        return Invite(payload: payload, payloadBytes: bytes, signature: signature)
    }

    /// The contact this invite describes.
    public var contact: Contact {
        Contact(
            id: IdentityKey(rawValue: payload.identityKey),
            displayName: payload.displayName,
            endpoints: payload.endpoints,
            deviceKeys: [payload.deviceKey],
            introduction: payload.introductionToken.map {
                Introduction(nonce: payload.nonce, expires: payload.expiresAt, token: $0)
            }
        )
    }
}

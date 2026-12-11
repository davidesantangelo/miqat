import CryptoKit
import Foundation
import MiQatCore

/// A message left with a friend (the "postino") for someone who is offline.
/// It is encrypted with HPKE to one of the recipient's device keys and signed by the sender,
/// so the friend can check who left it but can't read or change it.
public struct SealedEnvelope: Codable, Sendable, Hashable, Identifiable {
    /// One envelope must fit in one frame (64 KB) once encoded, so only text-sized payloads travel this way.
    public static let maxPayload = 32 * 1024
    static let info = Data("miqat-postino-v1".utf8)
    static let suite = HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly

    public let id: UUID
    public let sender: Data
    public let recipient: Data
    /// The public key it was sealed to: a prekey of the recipient's device, or the device key itself.
    public let deviceKey: Data
    public let encapsulatedKey: Data
    public let ciphertext: Data
    public let expires: Date
    public let signature: Data

    public enum Failure: Error, Equatable { case tooLarge, badSignature, wrongRecipient, expired, cannotOpen }

    struct Signed: Codable {
        let domain: String
        let id: UUID
        let sender: Data
        let recipient: Data
        let deviceKey: Data
        let encapsulatedKey: Data
        let ciphertext: Data
        let expires: Double
    }

    func signedBytes() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(Signed(domain: "miqat-envelope-v1", id: id, sender: sender, recipient: recipient,
                                         deviceKey: deviceKey, encapsulatedKey: encapsulatedKey,
                                         ciphertext: ciphertext, expires: expires.timeIntervalSince1970))
    }

    static func associatedData(id: UUID, sender: Data, recipient: Data) -> Data {
        Data(id.uuidString.utf8) + sender + recipient
    }

    public static func seal(_ payload: Data, from identity: Identity, to recipient: IdentityKey, deviceKey: Data,
                            lifetime: TimeInterval = 7 * 24 * 3600, now: Date = .now) throws -> SealedEnvelope {
        guard payload.count <= maxPayload else { throw Failure.tooLarge }
        let id = UUID()
        let sender = identity.publicKey.rawValue
        let key = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: deviceKey)
        var hpke = try HPKE.Sender(recipientKey: key, ciphersuite: suite, info: info)
        let ciphertext = try hpke.seal(payload, authenticating: associatedData(id: id, sender: sender,
                                                                              recipient: recipient.rawValue))
        let expires = Date(timeIntervalSince1970: (now.addingTimeInterval(lifetime).timeIntervalSince1970).rounded())
        let unsigned = SealedEnvelope(id: id, sender: sender, recipient: recipient.rawValue, deviceKey: deviceKey,
                                      encapsulatedKey: hpke.encapsulatedKey, ciphertext: ciphertext,
                                      expires: expires, signature: Data())
        return SealedEnvelope(id: id, sender: sender, recipient: recipient.rawValue, deviceKey: deviceKey,
                              encapsulatedKey: hpke.encapsulatedKey, ciphertext: ciphertext, expires: expires,
                              signature: try identity.signingKey.signature(for: unsigned.signedBytes()))
    }

    /// Checked by the postino before it agrees to hold the envelope, and by the recipient.
    public var isSignatureValid: Bool {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: sender),
              let bytes = try? signedBytes() else { return false }
        return key.isValidSignature(signature, for: bytes)
    }

    public var senderIdentity: IdentityKey? { sender.count == 32 ? IdentityKey(rawValue: sender) : nil }
    public var size: Int { ciphertext.count + encapsulatedKey.count + 200 }

    public func open(with device: DeviceKey, as me: IdentityKey, now: Date = .now) throws -> Data {
        try open(with: device.agreementKey, as: me, now: now)
    }

    /// Opens with the private key the envelope was sealed to: the device key or one of its prekeys.
    public func open(with privateKey: Curve25519.KeyAgreement.PrivateKey, as me: IdentityKey,
                     now: Date = .now) throws -> Data {
        guard recipient == me.rawValue, deviceKey == privateKey.publicKey.rawRepresentation else {
            throw Failure.wrongRecipient
        }
        guard expires > now else { throw Failure.expired }
        guard isSignatureValid else { throw Failure.badSignature }
        do {
            var hpke = try HPKE.Recipient(privateKey: privateKey, ciphersuite: Self.suite, info: Self.info,
                                          encapsulatedKey: encapsulatedKey)
            return try hpke.open(ciphertext, authenticating: Self.associatedData(id: id, sender: sender,
                                                                                recipient: recipient))
        } catch {
            throw Failure.cannotOpen
        }
    }
}

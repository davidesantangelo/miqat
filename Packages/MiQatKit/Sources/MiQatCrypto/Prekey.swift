import CryptoKit
import Foundation
import MiQatCore

extension SignedPrekey {
    struct Signed: Codable {
        let domain: String
        let deviceKey: Data
        let publicKey: Data
        let created: Double
    }

    static func signedBytes(deviceKey: Data, publicKey: Data, created: Date) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(Signed(domain: "miqat-prekey-v1", deviceKey: deviceKey, publicKey: publicKey,
                                         created: created.timeIntervalSince1970))
    }

    public static func create(publicKey: Data, device: DeviceKey, identity: Identity,
                              created: Date = .now) throws -> SignedPrekey {
        let created = Date(timeIntervalSince1970: created.timeIntervalSince1970.rounded())
        let deviceKey = device.agreementKey.publicKey.rawRepresentation
        let bytes = try signedBytes(deviceKey: deviceKey, publicKey: publicKey, created: created)
        return SignedPrekey(deviceKey: deviceKey, publicKey: publicKey, created: created,
                            signature: try identity.signingKey.signature(for: bytes))
    }

    public func isValid(for identity: IdentityKey) -> Bool {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: identity.rawValue),
              let bytes = try? Self.signedBytes(deviceKey: deviceKey, publicKey: publicKey, created: created)
        else { return false }
        return key.isValidSignature(signature, for: bytes)
    }
}

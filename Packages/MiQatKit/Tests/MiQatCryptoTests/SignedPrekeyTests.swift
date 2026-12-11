import CryptoKit
import Foundation
import MiQatCore
import Testing
@testable import MiQatCrypto

@Suite struct SignedPrekeyTests {
    let bob = try! Identity(seed: .generate())
    let bobDevice = DeviceKey()

    @Test func signatureBindsIdentityDeviceAndKey() throws {
        let secret = Curve25519.KeyAgreement.PrivateKey()
        let prekey = try SignedPrekey.create(publicKey: secret.publicKey.rawRepresentation, device: bobDevice,
                                             identity: bob)
        #expect(prekey.isValid(for: bob.publicKey))
        #expect(!prekey.isValid(for: try Identity(seed: .generate()).publicKey))

        let swapped = SignedPrekey(deviceKey: prekey.deviceKey,
                                   publicKey: Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation,
                                   created: prekey.created, signature: prekey.signature)
        #expect(!swapped.isValid(for: bob.publicKey))
        let decoded = try JSONDecoder().decode(SignedPrekey.self, from: JSONEncoder().encode(prekey))
        #expect(decoded.isValid(for: bob.publicKey))
    }

    @Test func oldPrekeysAreNotUsed() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let prekey = try SignedPrekey.create(publicKey: Data(count: 32), device: bobDevice, identity: bob, created: now)
        #expect(prekey.isUsable(now: now.addingTimeInterval(SignedPrekey.rotation)))
        #expect(!prekey.isUsable(now: now.addingTimeInterval(SignedPrekey.retention)))
    }

    @Test func envelopeSealedToPrekeyOpensOnlyWithIt() throws {
        let alice = try Identity(seed: .generate())
        let secret = Curve25519.KeyAgreement.PrivateKey()
        let envelope = try SealedEnvelope.seal(Data("later".utf8), from: alice, to: bob.publicKey,
                                               deviceKey: secret.publicKey.rawRepresentation)
        #expect(try envelope.open(with: secret, as: bob.publicKey) == Data("later".utf8))
        #expect(throws: SealedEnvelope.Failure.wrongRecipient) {
            try envelope.open(with: bobDevice, as: bob.publicKey)
        }
    }
}

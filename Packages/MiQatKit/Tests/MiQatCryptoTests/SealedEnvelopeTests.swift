import Foundation
import MiQatCore
import Testing
@testable import MiQatCrypto

@Suite struct SealedEnvelopeTests {
    let alice = try! Identity(seed: .generate())
    let bob = try! Identity(seed: .generate())
    let bobDevice = DeviceKey()

    var bobKey: Data { bobDevice.agreementKey.publicKey.rawRepresentation }

    @Test func onlyTheRecipientDeviceOpensIt() throws {
        let payload = Data("see you at 8".utf8)
        let envelope = try SealedEnvelope.seal(payload, from: alice, to: bob.publicKey, deviceKey: bobKey)
        #expect(envelope.isSignatureValid)
        #expect(envelope.senderIdentity == alice.publicKey)
        #expect(try envelope.open(with: bobDevice, as: bob.publicKey) == payload)
        #expect(envelope.ciphertext != payload)
        #expect(throws: SealedEnvelope.Failure.wrongRecipient) {
            try envelope.open(with: DeviceKey(), as: bob.publicKey)
        }
        let decoded = try JSONDecoder().decode(SealedEnvelope.self, from: JSONEncoder().encode(envelope))
        #expect(try decoded.open(with: bobDevice, as: bob.publicKey) == payload)
    }

    @Test func tamperingAndExpiryAreDetected() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let envelope = try SealedEnvelope.seal(Data("hi".utf8), from: alice, to: bob.publicKey, deviceKey: bobKey,
                                               lifetime: 60, now: now)
        var bytes = envelope.ciphertext
        bytes[bytes.startIndex] ^= 1
        let tampered = SealedEnvelope(id: envelope.id, sender: envelope.sender, recipient: envelope.recipient,
                                      deviceKey: envelope.deviceKey, encapsulatedKey: envelope.encapsulatedKey,
                                      ciphertext: bytes, expires: envelope.expires, signature: envelope.signature)
        #expect(!tampered.isSignatureValid)
        #expect(throws: SealedEnvelope.Failure.badSignature) {
            try tampered.open(with: bobDevice, as: bob.publicKey, now: now)
        }
        #expect(throws: SealedEnvelope.Failure.expired) {
            try envelope.open(with: bobDevice, as: bob.publicKey, now: now.addingTimeInterval(120))
        }
    }

    @Test func largePayloadsAreRefused() {
        #expect(throws: SealedEnvelope.Failure.tooLarge) {
            try SealedEnvelope.seal(Data(count: SealedEnvelope.maxPayload + 1), from: alice, to: bob.publicKey,
                                    deviceKey: bobKey)
        }
    }
}

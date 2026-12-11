import Foundation
import Testing
@testable import MiQatCrypto

@Suite struct IdentityTests {
    @Test func sameSeedSameIdentity() throws {
        let seed = RecoverySeed.generate()
        let a = try Identity(seed: seed)
        let b = try Identity(seed: seed)
        #expect(a.publicKey == b.publicKey)
    }

    @Test func differentSeedsDifferentIdentities() throws {
        let a = try Identity(seed: .generate())
        let b = try Identity(seed: .generate())
        #expect(a.publicKey != b.publicKey)
    }

    @Test func rejectsShortSeed() {
        #expect(throws: IdentityError.invalidSeedLength) {
            try RecoverySeed(bytes: Data(count: 16))
        }
    }

    @Test func fingerprintHasTwelveGroupsOfFiveDigits() throws {
        let identity = try Identity(seed: .generate())
        let groups = identity.fingerprint.split(separator: " ")
        #expect(groups.count == 12)
        #expect(groups.allSatisfy { $0.count == 5 && $0.allSatisfy(\.isNumber) })
    }

    @Test func deviceCertificateVerifies() throws {
        let identity = try Identity(seed: .generate())
        let device = DeviceKey()
        let cert = try device.certificate(signedBy: identity)
        let pub = device.agreementKey.publicKey.rawRepresentation
        #expect(DeviceKey.verify(devicePublicKey: pub, certificate: cert, identity: identity.publicKey))

        let stranger = try Identity(seed: .generate())
        #expect(!DeviceKey.verify(devicePublicKey: pub, certificate: cert, identity: stranger.publicKey))
    }
}

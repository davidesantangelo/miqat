import CryptoKit
import Foundation
import Testing
@testable import MiQatCrypto

private struct Vector: Decodable {
    struct Message: Decodable { let payload: String; let ciphertext: String }
    let init_prologue: String
    let init_static: String
    let init_ephemeral: String
    let init_remote_static: String
    let resp_static: String
    let resp_ephemeral: String
    let handshake_hash: String
    let messages: [Message]
}

private func hex(_ s: String) -> Data {
    var data = Data()
    var index = s.startIndex
    while index < s.endIndex {
        let next = s.index(index, offsetBy: 2)
        data.append(UInt8(s[index..<next], radix: 16)!)
        index = next
    }
    return data
}

@Suite struct NoiseTests {
    /// Noise_IK_25519_ChaChaPoly_SHA256 vector from the cacophony test suite.
    @Test func cacophonyVector() throws {
        let url = try #require(Bundle.module.url(forResource: "noise-ik-vector", withExtension: "json"))
        let v = try JSONDecoder().decode(Vector.self, from: Data(contentsOf: url))
        typealias Key = Curve25519.KeyAgreement.PrivateKey

        var initiator = try NoiseIK(
            role: .initiator,
            prologue: hex(v.init_prologue),
            localStatic: Key(rawRepresentation: hex(v.init_static)),
            remoteStatic: .init(rawRepresentation: hex(v.init_remote_static)),
            ephemeral: Key(rawRepresentation: hex(v.init_ephemeral))
        )
        var responder = try NoiseIK(
            role: .responder,
            prologue: hex(v.init_prologue),
            localStatic: Key(rawRepresentation: hex(v.resp_static)),
            ephemeral: Key(rawRepresentation: hex(v.resp_ephemeral))
        )

        let m0 = try initiator.writeMessage(hex(v.messages[0].payload))
        #expect(m0 == hex(v.messages[0].ciphertext))
        #expect(try responder.readMessage(m0) == hex(v.messages[0].payload))

        let m1 = try responder.writeMessage(hex(v.messages[1].payload))
        #expect(m1 == hex(v.messages[1].ciphertext))
        #expect(try initiator.readMessage(m1) == hex(v.messages[1].payload))

        #expect(initiator.handshakeHash == hex(v.handshake_hash))
        #expect(responder.handshakeHash == hex(v.handshake_hash))

        var i = try initiator.transport()
        var r = try responder.transport()
        for (n, message) in v.messages.enumerated().dropFirst(2) {
            let payload = hex(message.payload)
            if n % 2 == 0 {
                let c = try i.encrypt(payload)
                #expect(c == hex(message.ciphertext))
                #expect(try r.decrypt(c) == payload)
            } else {
                let c = try r.encrypt(payload)
                #expect(c == hex(message.ciphertext))
                #expect(try i.decrypt(c) == payload)
            }
        }
    }

    @Test func responderLearnsInitiatorStatic() throws {
        let a = Curve25519.KeyAgreement.PrivateKey(), b = Curve25519.KeyAgreement.PrivateKey()
        var initiator = try NoiseIK(role: .initiator, localStatic: a, remoteStatic: b.publicKey)
        var responder = try NoiseIK(role: .responder, localStatic: b)
        _ = try responder.readMessage(try initiator.writeMessage(Data("hi".utf8)))
        #expect(responder.remoteStatic?.rawRepresentation == a.publicKey.rawRepresentation)
        _ = try initiator.readMessage(try responder.writeMessage())
        #expect(initiator.isComplete && responder.isComplete)
    }

    @Test func wrongResponderKeyFails() throws {
        let a = Curve25519.KeyAgreement.PrivateKey()
        let b = Curve25519.KeyAgreement.PrivateKey(), impostor = Curve25519.KeyAgreement.PrivateKey()
        var initiator = try NoiseIK(role: .initiator, localStatic: a, remoteStatic: b.publicKey)
        var responder = try NoiseIK(role: .responder, localStatic: impostor)
        #expect(throws: NoiseError.decryptionFailed) {
            try responder.readMessage(try initiator.writeMessage())
        }
    }

    @Test func tamperedTransportMessageFails() throws {
        let a = Curve25519.KeyAgreement.PrivateKey(), b = Curve25519.KeyAgreement.PrivateKey()
        var initiator = try NoiseIK(role: .initiator, localStatic: a, remoteStatic: b.publicKey)
        var responder = try NoiseIK(role: .responder, localStatic: b)
        _ = try responder.readMessage(try initiator.writeMessage())
        _ = try initiator.readMessage(try responder.writeMessage())
        var i = try initiator.transport(), r = try responder.transport()
        var c = try i.encrypt(Data("hello".utf8))
        c[c.startIndex] ^= 0x01
        #expect(throws: NoiseError.decryptionFailed) { try r.decrypt(c) }
    }
}

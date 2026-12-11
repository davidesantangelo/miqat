import CryptoKit
import Foundation

public enum NoiseError: Error, Equatable {
    case missingRemoteStatic
    case messageTooShort
    case messageTooLong
    case decryptionFailed
    case wrongState
    case nonceExhausted
}

/// Noise CipherState with ChaChaPoly: 96-bit nonce = 4 zero bytes + 64-bit little-endian counter.
public struct NoiseCipherState: Sendable {
    var key: SymmetricKey?
    var nonce: UInt64 = 0

    init(key: SymmetricKey? = nil) { self.key = key }

    var hasKey: Bool { key != nil }

    static func nonceData(_ n: UInt64) -> Data {
        var data = Data(count: 4)
        withUnsafeBytes(of: n.littleEndian) { data.append(contentsOf: $0) }
        return data
    }

    mutating func encrypt(ad: Data, plaintext: Data) throws -> Data {
        guard let key else { return plaintext }
        guard nonce < UInt64.max else { throw NoiseError.nonceExhausted }
        let box = try ChaChaPoly.seal(plaintext, using: key,
                                      nonce: ChaChaPoly.Nonce(data: Self.nonceData(nonce)),
                                      authenticating: ad)
        nonce += 1
        // SealedBox.ciphertext is a slice of the combined box; rebase it so indices start at 0.
        return Data(box.ciphertext) + Data(box.tag)
    }

    mutating func decrypt(ad: Data, ciphertext: Data) throws -> Data {
        guard let key else { return ciphertext }
        guard nonce < UInt64.max else { throw NoiseError.nonceExhausted }
        guard ciphertext.count >= 16 else { throw NoiseError.messageTooShort }
        do {
            let box = try ChaChaPoly.SealedBox(
                nonce: ChaChaPoly.Nonce(data: Self.nonceData(nonce)),
                ciphertext: ciphertext.prefix(ciphertext.count - 16),
                tag: ciphertext.suffix(16)
            )
            let plaintext = try ChaChaPoly.open(box, using: key, authenticating: ad)
            nonce += 1
            return plaintext
        } catch {
            throw NoiseError.decryptionFailed
        }
    }
}

/// Noise SymmetricState with SHA-256.
struct NoiseSymmetricState: Sendable {
    var ck: Data
    var h: Data
    var cipher = NoiseCipherState()

    init(protocolName: String) {
        let name = Data(protocolName.utf8)
        if name.count <= 32 {
            h = name + Data(count: 32 - name.count)
        } else {
            h = Data(SHA256.hash(data: name))
        }
        ck = h
    }

    mutating func mixHash(_ data: Data) {
        h = Data(SHA256.hash(data: h + data))
    }

    mutating func mixKey(_ ikm: Data) {
        let out = Self.hkdf(chainingKey: ck, ikm: ikm)
        ck = out.0
        cipher = NoiseCipherState(key: SymmetricKey(data: out.1))
    }

    mutating func encryptAndHash(_ plaintext: Data) throws -> Data {
        let c = try cipher.encrypt(ad: h, plaintext: plaintext)
        mixHash(c)
        return c
    }

    mutating func decryptAndHash(_ ciphertext: Data) throws -> Data {
        let p = try cipher.decrypt(ad: h, ciphertext: ciphertext)
        mixHash(ciphertext)
        return p
    }

    func split() -> (NoiseCipherState, NoiseCipherState) {
        let out = Self.hkdf(chainingKey: ck, ikm: Data())
        return (NoiseCipherState(key: SymmetricKey(data: out.0)), NoiseCipherState(key: SymmetricKey(data: out.1)))
    }

    /// Noise HKDF with two outputs (HMAC-SHA256).
    static func hkdf(chainingKey: Data, ikm: Data) -> (Data, Data) {
        let temp = SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: ikm, using: SymmetricKey(data: chainingKey))))
        let out1 = Data(HMAC<SHA256>.authenticationCode(for: Data([0x01]), using: temp))
        let out2 = Data(HMAC<SHA256>.authenticationCode(for: out1 + Data([0x02]), using: temp))
        return (out1, out2)
    }
}

/// Encrypted transport after a completed handshake.
public struct NoiseTransport: Sendable {
    var sender: NoiseCipherState
    var receiver: NoiseCipherState

    public mutating func encrypt(_ plaintext: Data) throws -> Data {
        guard plaintext.count <= NoiseIK.maxMessageLength - 16 else { throw NoiseError.messageTooLong }
        return try sender.encrypt(ad: Data(), plaintext: plaintext)
    }

    public mutating func decrypt(_ ciphertext: Data) throws -> Data {
        try receiver.decrypt(ad: Data(), ciphertext: ciphertext)
    }
}

/// Noise_IK_25519_ChaChaPoly_SHA256.
///
///     <- s
///     ...
///     -> e, es, s, ss
///     <- e, ee, se
public struct NoiseIK: Sendable {
    public static let protocolName = "Noise_IK_25519_ChaChaPoly_SHA256"
    public static let maxMessageLength = 65535

    public enum Role: Sendable { case initiator, responder }

    public let role: Role
    private var state: NoiseSymmetricState
    private let s: Curve25519.KeyAgreement.PrivateKey
    private var e: Curve25519.KeyAgreement.PrivateKey?
    private let fixedEphemeral: Curve25519.KeyAgreement.PrivateKey?
    public private(set) var remoteStatic: Curve25519.KeyAgreement.PublicKey?
    private var re: Curve25519.KeyAgreement.PublicKey?
    private var step = 0

    /// - Parameters:
    ///   - remoteStatic: required for the initiator (it comes from the invite).
    ///   - ephemeral: only for test vectors; a fresh key is generated otherwise.
    public init(role: Role,
                prologue: Data = Data(),
                localStatic: Curve25519.KeyAgreement.PrivateKey,
                remoteStatic: Curve25519.KeyAgreement.PublicKey? = nil,
                ephemeral: Curve25519.KeyAgreement.PrivateKey? = nil) throws {
        self.role = role
        self.s = localStatic
        self.fixedEphemeral = ephemeral
        self.state = NoiseSymmetricState(protocolName: Self.protocolName)
        state.mixHash(prologue)
        switch role {
        case .initiator:
            guard let remoteStatic else { throw NoiseError.missingRemoteStatic }
            self.remoteStatic = remoteStatic
            state.mixHash(remoteStatic.rawRepresentation)
        case .responder:
            state.mixHash(localStatic.publicKey.rawRepresentation)
        }
    }

    public var isComplete: Bool { step == 2 }
    public var handshakeHash: Data { state.h }

    private static func dh(_ priv: Curve25519.KeyAgreement.PrivateKey,
                           _ pub: Curve25519.KeyAgreement.PublicKey) throws -> Data {
        try priv.sharedSecretFromKeyAgreement(with: pub).withUnsafeBytes { Data($0) }
    }

    public mutating func writeMessage(_ payload: Data = Data()) throws -> Data {
        var out = Data()
        switch (role, step) {
        case (.initiator, 0):
            guard let rs = remoteStatic else { throw NoiseError.missingRemoteStatic }
            let e = fixedEphemeral ?? Curve25519.KeyAgreement.PrivateKey()
            self.e = e
            out += e.publicKey.rawRepresentation
            state.mixHash(e.publicKey.rawRepresentation)
            state.mixKey(try Self.dh(e, rs))                       // es
            out += try state.encryptAndHash(s.publicKey.rawRepresentation) // s
            state.mixKey(try Self.dh(s, rs))                       // ss
            out += try state.encryptAndHash(payload)
        case (.responder, 1):
            guard let re, let rs = remoteStatic else { throw NoiseError.wrongState }
            let e = fixedEphemeral ?? Curve25519.KeyAgreement.PrivateKey()
            self.e = e
            out += e.publicKey.rawRepresentation
            state.mixHash(e.publicKey.rawRepresentation)
            state.mixKey(try Self.dh(e, re))                       // ee
            state.mixKey(try Self.dh(e, rs))                       // se
            out += try state.encryptAndHash(payload)
        default:
            throw NoiseError.wrongState
        }
        step += 1
        guard out.count <= Self.maxMessageLength else { throw NoiseError.messageTooLong }
        return out
    }

    public mutating func readMessage(_ message: Data) throws -> Data {
        guard message.count <= Self.maxMessageLength else { throw NoiseError.messageTooLong }
        var rest = message
        func take(_ n: Int) throws -> Data {
            guard rest.count >= n else { throw NoiseError.messageTooShort }
            let chunk = Data(rest.prefix(n))
            rest = Data(rest.dropFirst(n))
            return chunk
        }
        let payload: Data
        switch (role, step) {
        case (.responder, 0):
            let reData = try take(32)
            let re = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: reData)
            self.re = re
            state.mixHash(reData)
            state.mixKey(try Self.dh(s, re))                       // es
            let rsData = try state.decryptAndHash(try take(48))   // s
            let rs = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: rsData)
            remoteStatic = rs
            state.mixKey(try Self.dh(s, rs))                       // ss
            payload = try state.decryptAndHash(rest)
        case (.initiator, 1):
            guard let e else { throw NoiseError.wrongState }
            let reData = try take(32)
            let re = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: reData)
            self.re = re
            state.mixHash(reData)
            state.mixKey(try Self.dh(e, re))                       // ee
            state.mixKey(try Self.dh(s, re))                       // se
            payload = try state.decryptAndHash(rest)
        default:
            throw NoiseError.wrongState
        }
        step += 1
        return payload
    }

    /// The transport keys, once both handshake messages have been processed.
    public func transport() throws -> NoiseTransport {
        guard isComplete else { throw NoiseError.wrongState }
        let (c1, c2) = state.split()
        switch role {
        case .initiator: return NoiseTransport(sender: c1, receiver: c2)
        case .responder: return NoiseTransport(sender: c2, receiver: c1)
        }
    }
}

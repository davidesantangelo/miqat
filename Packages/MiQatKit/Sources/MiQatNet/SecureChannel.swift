import CryptoKit
import Foundation
import MiQatCore
import MiQatCrypto

public enum ChannelError: Error, Equatable {
    case badHello
    case untrustedDevice
}

/// Sent inside the Noise handshake payloads: who the static key belongs to.
struct PeerHello: Codable, Sendable {
    var identityKey: Data
    var deviceCertificate: Data
    var displayName: String
}

/// A Noise IK session over a framed TCP connection.
public actor SecureChannel {
    static let prologue = Data("MiQat/1".utf8)

    private let connection: FramedConnection
    private var transport: NoiseTransport
    public nonisolated let remoteIdentity: IdentityKey
    public nonisolated let remoteDeviceKey: Data
    public nonisolated let remoteName: String
    /// Whether this Mac opened the channel.
    public nonisolated let isInitiator: Bool

    private init(connection: FramedConnection, transport: NoiseTransport, hello: PeerHello, deviceKey: Data,
                 isInitiator: Bool) {
        self.isInitiator = isInitiator
        self.connection = connection
        self.transport = transport
        self.remoteIdentity = IdentityKey(rawValue: hello.identityKey)
        self.remoteDeviceKey = deviceKey
        self.remoteName = hello.displayName
    }

    static func hello(for account: LocalAccount) throws -> Data {
        try JSONEncoder().encode(PeerHello(
            identityKey: account.identity.publicKey.rawValue,
            deviceCertificate: try account.device.certificate(signedBy: account.identity),
            displayName: account.displayName
        ))
    }

    static func verify(_ payload: Data, deviceKey: Data) throws -> PeerHello {
        guard let hello = try? JSONDecoder().decode(PeerHello.self, from: payload),
              hello.identityKey.count == 32
        else { throw ChannelError.badHello }
        guard DeviceKey.verify(devicePublicKey: deviceKey, certificate: hello.deviceCertificate,
                               identity: IdentityKey(rawValue: hello.identityKey))
        else { throw ChannelError.untrustedDevice }
        return hello
    }

    /// Opens a session to a Mac whose device key we know (from an invite).
    public static func initiate(over connection: FramedConnection, account: LocalAccount,
                                remoteDeviceKey: Data) async throws -> SecureChannel {
        var noise = try NoiseIK(
            role: .initiator, prologue: prologue,
            localStatic: account.device.agreementKey,
            remoteStatic: .init(rawRepresentation: remoteDeviceKey)
        )
        try await connection.send(try noise.writeMessage(try hello(for: account)))
        let reply = try noise.readMessage(try await connection.receive())
        let hello = try verify(reply, deviceKey: remoteDeviceKey)
        return SecureChannel(connection: connection, transport: try noise.transport(), hello: hello,
                             deviceKey: remoteDeviceKey, isInitiator: true)
    }

    /// Answers a session opened by another Mac. The caller decides whether the identity is a contact.
    public static func accept(over connection: FramedConnection, account: LocalAccount) async throws -> SecureChannel {
        var noise = try NoiseIK(role: .responder, prologue: prologue, localStatic: account.device.agreementKey)
        let payload = try noise.readMessage(try await connection.receive())
        guard let deviceKey = noise.remoteStatic?.rawRepresentation else { throw ChannelError.badHello }
        let hello = try verify(payload, deviceKey: deviceKey)
        try await connection.send(try noise.writeMessage(try Self.hello(for: account)))
        return SecureChannel(connection: connection, transport: try noise.transport(), hello: hello,
                             deviceKey: deviceKey, isInitiator: false)
    }

    /// Encrypts and hands the frame to the connection in one step, so nonce order matches wire order.
    public func send(_ plaintext: Data) throws {
        try connection.enqueue(try transport.encrypt(plaintext))
    }

    public func receive() async throws -> Data {
        let frame = try await connection.receive()
        return try transport.decrypt(frame)
    }

    public nonisolated func close() {
        connection.cancel()
    }
}

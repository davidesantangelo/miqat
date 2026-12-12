import CryptoKit
import Foundation
import MiQatCore

/// The user on this Mac: identity (from the recovery seed), this Mac's device key and a display name.
public struct LocalAccount: Sendable {
    public let identity: Identity
    public let device: DeviceKey
    public let displayName: String

    public func invite(endpoints: [Endpoint] = [], now: Date = .now) throws -> Invite {
        try Invite.create(identity: identity, device: device, displayName: displayName,
                          endpoints: endpoints, now: now)
    }
}

/// Creates, restores and loads the local account from a `SecretStore` (the Keychain in the app).
public struct AccountStore: Sendable {
    enum Key {
        static let seed = "recovery-seed"
        static let device = "device-key"
        static let name = "display-name"
    }

    /// The accounts this store writes, for moving them into a `BundledSecretStore`.
    public static let secretAccounts = [Key.seed, Key.device, Key.name]

    let secrets: SecretStore

    public init(secrets: SecretStore) { self.secrets = secrets }

    public func load() throws -> LocalAccount? {
        guard let seedBytes = try secrets.read(Key.seed),
              let deviceBytes = try secrets.read(Key.device)
        else { return nil }
        let name = try secrets.read(Key.name).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return LocalAccount(
            identity: try Identity(seed: RecoverySeed(bytes: seedBytes)),
            device: DeviceKey(agreementKey: try .init(rawRepresentation: deviceBytes)),
            displayName: name
        )
    }

    /// New identity. Returns the 64-character recovery key the user must save.
    public func create(displayName: String) throws -> (account: LocalAccount, recoveryKey: String) {
        let seed = RecoverySeed.generate()
        let account = try save(seed: seed, displayName: displayName)
        return (account, RecoveryKey.string(for: seed))
    }

    /// Same identity on a new Mac, with a fresh device key. Takes the recovery key, a saved key file's text,
    /// or the 24 words of earlier versions.
    public func restore(recoveryKey: String, displayName: String) throws -> LocalAccount {
        try save(seed: try RecoveryKey.parse(recoveryKey), displayName: displayName)
    }

    /// The recovery key of the stored identity, for "Show recovery key".
    public func recoveryKey() throws -> String? {
        guard let seedBytes = try secrets.read(Key.seed) else { return nil }
        return RecoveryKey.string(for: try RecoverySeed(bytes: seedBytes))
    }

    public func rename(_ displayName: String) throws {
        try secrets.write(Data(displayName.utf8), account: Key.name)
    }

    /// Removes the identity from this Mac. Without the recovery key it cannot be recovered.
    public func reset() throws {
        try secrets.delete(Key.seed)
        try secrets.delete(Key.device)
        try secrets.delete(Key.name)
    }

    private func save(seed: RecoverySeed, displayName: String) throws -> LocalAccount {
        let device = DeviceKey()
        try secrets.write(seed.bytes, account: Key.seed)
        try secrets.write(device.agreementKey.rawRepresentation, account: Key.device)
        try secrets.write(Data(displayName.utf8), account: Key.name)
        return LocalAccount(identity: try Identity(seed: seed), device: device, displayName: displayName)
    }
}

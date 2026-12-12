import Foundation
import Testing
@testable import MiQatCrypto

@Suite struct AccountTests {
    @Test func createThenLoad() throws {
        let store = AccountStore(secrets: InMemorySecretStore())
        #expect(try store.load() == nil)

        let (account, key) = try store.create(displayName: "Davide")
        #expect(key.count == RecoveryKey.length)

        let loaded = try #require(try store.load())
        #expect(loaded.identity.publicKey == account.identity.publicKey)
        #expect(loaded.device.agreementKey.publicKey.rawRepresentation
                == account.device.agreementKey.publicKey.rawRepresentation)
        #expect(loaded.displayName == "Davide")
        #expect(try store.recoveryKey() == key)
    }

    @Test func restoreOnAnotherMacKeepsIdentityWithNewDevice() throws {
        let first = AccountStore(secrets: InMemorySecretStore())
        let (original, key) = try first.create(displayName: "Davide")

        let second = AccountStore(secrets: InMemorySecretStore())
        let restored = try second.restore(recoveryKey: key, displayName: "Davide (MacBook)")

        #expect(restored.identity.publicKey == original.identity.publicKey)
        #expect(restored.device.agreementKey.publicKey.rawRepresentation
                != original.device.agreementKey.publicKey.rawRepresentation)
        #expect(restored.identity.fingerprint == original.identity.fingerprint)
    }

    @Test func resetRemovesEverything() throws {
        let store = AccountStore(secrets: InMemorySecretStore())
        _ = try store.create(displayName: "Davide")
        try store.reset()
        #expect(try store.load() == nil)
    }
}

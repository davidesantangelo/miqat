import Foundation
import Testing
@testable import MiQatCrypto

@Suite struct BundledSecretStoreTests {
    @Test func readsTheBackingStoreOncePerLaunch() throws {
        let items = InMemorySecretStore()
        let first = AccountStore(secrets: BundledSecretStore(items: items))
        let (created, words) = try first.create(displayName: "Davide")
        #expect(items.accounts == [BundledSecretStore.bundleAccount])

        let before = items.reads
        let secrets = BundledSecretStore(items: items)
        let second = AccountStore(secrets: secrets)
        let loaded = try #require(try second.load())
        #expect(try second.recoveryWords() == words)
        #expect(try second.recoveryWords() == words)
        #expect(items.reads - before == 1)
        #expect(loaded.identity.publicKey == created.identity.publicKey)
        #expect(loaded.displayName == "Davide")
    }

    @Test func movesOneItemPerSecretIntoOneItem() throws {
        let items = InMemorySecretStore()
        let (old, words) = try AccountStore(secrets: items).create(displayName: "Davide")
        #expect(items.accounts == Set(AccountStore.secretAccounts))

        let store = AccountStore(secrets: BundledSecretStore(items: items, legacyAccounts: AccountStore.secretAccounts))
        let loaded = try #require(try store.load())
        #expect(loaded.identity.publicKey == old.identity.publicKey)
        #expect(try store.recoveryWords() == words)
        #expect(items.accounts == [BundledSecretStore.bundleAccount])

        // A fresh launch finds the single item.
        let again = AccountStore(secrets: BundledSecretStore(items: items, legacyAccounts: AccountStore.secretAccounts))
        #expect(try again.load()?.identity.publicKey == old.identity.publicKey)
    }

    @Test func resetRemovesTheItem() throws {
        let items = InMemorySecretStore()
        let store = AccountStore(secrets: BundledSecretStore(items: items))
        _ = try store.create(displayName: "Davide")
        try store.reset()
        #expect(items.accounts.isEmpty)
        #expect(try AccountStore(secrets: BundledSecretStore(items: items)).load() == nil)
    }
}

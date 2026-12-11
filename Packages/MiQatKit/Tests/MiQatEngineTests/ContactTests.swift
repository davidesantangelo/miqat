import Foundation
import MiQatCore
import MiQatCrypto
import MiQatEngine
import MiQatStore
import Testing

@Suite struct ContactTests {
    @Test func inviteAddsContactAndSecondMacMerges() async throws {
        let engine = Engine(store: InMemoryStore())
        let seed = RecoverySeed.generate()
        let identity = try Identity(seed: seed)
        let macA = DeviceKey(), macB = DeviceKey()

        let first = try Invite.create(identity: identity, device: macA, displayName: "Davide")
        try await engine.addContact(from: Invite.parse(first.link))
        let second = try Invite.create(identity: identity, device: macB, displayName: "Davide")
        try await engine.addContact(from: Invite.parse(second.link))

        let contacts = try await engine.contacts()
        #expect(contacts.count == 1)
        #expect(contacts.first?.deviceKeys.count == 2)
    }
}

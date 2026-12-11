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

    func eventually(_ condition: () async throws -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            if try await condition() { return true }
            try await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    /// Alice's device key is visible on the LAN, so knowing it must not be enough to become her
    /// contact: Mallory, who never got an invite, is turned away; Bob, who has one, gets in.
    @Test(.timeLimit(.minutes(1))) func strangersNeedAnInvite() async throws {
        let secrets = { AccountStore(secrets: InMemorySecretStore()) }
        let alice = try secrets().create(displayName: "Alice").account
        let mallory = try secrets().create(displayName: "Alice's bank").account
        let bob = try secrets().create(displayName: "Bob").account
        let aliceEngine = Engine(store: InMemoryStore())
        let malloryStore = InMemoryStore()
        let malloryEngine = Engine(store: malloryStore)
        let bobEngine = Engine(store: InMemoryStore())
        defer { Task { await aliceEngine.stop(); await malloryEngine.stop(); await bobEngine.stop() } }

        let port = try await aliceEngine.start(account: alice, bonjour: false, portMapping: false)
        try await malloryEngine.start(account: mallory, bonjour: false, portMapping: false)
        try await bobEngine.start(account: bob, bonjour: false, portMapping: false)
        let invite = try Invite.parse(alice.invite(endpoints: [Endpoint(host: "127.0.0.1", port: port, kind: .lan)]).link)

        var stranger = invite.contact
        stranger.introduction = nil
        try await malloryStore.save(stranger)
        await malloryEngine.connect(to: alice.identity.publicKey)
        try await Task.sleep(for: .seconds(1))
        #expect(try await aliceEngine.contacts().isEmpty)
        #expect(await !malloryEngine.onlineContacts.contains(alice.identity.publicKey))

        try await bobEngine.addContact(from: invite)
        #expect(try await eventually {
            try await aliceEngine.contacts().map(\.id) == [bob.identity.publicKey]
        })
    }
}

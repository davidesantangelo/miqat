import Foundation
import MiQatCore
import MiQatCrypto
import MiQatEngine
import MiQatStore
import Testing

/// Alice writes to Bob while he is offline; their friend Paul holds the sealed message and
/// hands it to Bob when he comes online, even though Alice is gone by then.
@Suite(.serialized) struct PostinoTests {
    func account(_ name: String) throws -> LocalAccount {
        try AccountStore(secrets: InMemorySecretStore()).create(displayName: name).account
    }

    func eventually(_ condition: () async throws -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            if try await condition() { return true }
            try await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    @Test(.timeLimit(.minutes(1))) func friendDeliversWhileSenderIsOffline() async throws {
        let alice = try account("Alice"), bob = try account("Bob"), paul = try account("Paul")
        let aliceStore = try SQLiteStore.inMemory()
        let aliceEngine = Engine(store: aliceStore)
        let bobEngine = Engine(store: try SQLiteStore.inMemory())
        let paulEngine = Engine(store: try SQLiteStore.inMemory())
        defer { Task { await aliceEngine.stop(); await bobEngine.stop(); await paulEngine.stop() } }

        let paulPort = try await paulEngine.start(account: paul, bonjour: false, portMapping: false)
        await paulEngine.setActsAsPostino(true)
        let alicePort = try await aliceEngine.start(account: alice, bonjour: false, portMapping: false)
        let bobPort = UInt16.random(in: 50000...60000)

        let paulInvite = try Invite.parse(paul.invite(endpoints: [Endpoint(host: "127.0.0.1", port: paulPort, kind: .lan)]).link)
        let bobInvite = try Invite.parse(bob.invite(endpoints: [Endpoint(host: "127.0.0.1", port: bobPort, kind: .lan)]).link)
        let aliceInvite = try Invite.parse(alice.invite(endpoints: [Endpoint(host: "127.0.0.1", port: alicePort, kind: .lan)]).link)

        // Paul knows Bob; Alice knows Paul and Bob. Bob is offline.
        try await paulEngine.addContact(from: bobInvite)
        try await aliceEngine.addContact(from: paulInvite)
        try await aliceEngine.addContact(from: bobInvite)
        #expect(try await eventually { await aliceEngine.onlineContacts.contains(paul.identity.publicKey) })

        // Alice can't reach Bob, so the message goes to Paul and shows as handed to a friend.
        let sent = try await aliceEngine.send("Left with Paul", to: bob.identity.publicKey)
        #expect(try await eventually {
            try await aliceEngine.message(id: sent.id)?.status == .viaRelay
        })

        // Alice leaves. Bob comes online and meets only Paul.
        await aliceEngine.stop()
        try await bobEngine.start(account: bob, port: bobPort, bonjour: false, portMapping: false)
        try await bobEngine.addContact(from: aliceInvite)
        try await bobEngine.addContact(from: paulInvite)
        #expect(try await eventually {
            try await bobEngine.messages(with: alice.identity.publicKey).contains { $0.id == sent.id }
        })

        // When Alice is back, Bob's ack reaches her and the message turns delivered.
        let aliceAgain = Engine(store: aliceStore)
        try await aliceAgain.start(account: alice, bonjour: false, portMapping: false)
        defer { Task { await aliceAgain.stop() } }
        #expect(try await eventually {
            try await aliceAgain.message(id: sent.id)?.status == .delivered
        })
    }

    /// After Alice and Bob have met once, Alice holds Bob's signed prekey; a message left with Paul
    /// is sealed to that prekey and Bob opens it with the private prekey kept in his store.
    @Test(.timeLimit(.minutes(1))) func envelopesAreSealedToPrekeys() async throws {
        let alice = try account("Alice"), bob = try account("Bob"), paul = try account("Paul")
        let aliceStore = try SQLiteStore.inMemory(), bobStore = try SQLiteStore.inMemory()
        let aliceEngine = Engine(store: aliceStore)
        let bobEngine = Engine(store: bobStore)
        let paulStore = try SQLiteStore.inMemory()
        let paulEngine = Engine(store: paulStore)
        defer { Task { await aliceEngine.stop(); await bobEngine.stop(); await paulEngine.stop() } }

        let paulPort = try await paulEngine.start(account: paul, bonjour: false, portMapping: false)
        await paulEngine.setActsAsPostino(true)
        let alicePort = try await aliceEngine.start(account: alice, bonjour: false, portMapping: false)
        let bobPort = try await bobEngine.start(account: bob, bonjour: false, portMapping: false)

        let paulInvite = try Invite.parse(paul.invite(endpoints: [Endpoint(host: "127.0.0.1", port: paulPort, kind: .lan)]).link)
        let bobInvite = try Invite.parse(bob.invite(endpoints: [Endpoint(host: "127.0.0.1", port: bobPort, kind: .lan)]).link)
        let aliceInvite = try Invite.parse(alice.invite(endpoints: [Endpoint(host: "127.0.0.1", port: alicePort, kind: .lan)]).link)

        try await paulEngine.addContact(from: bobInvite)
        try await bobEngine.addContact(from: paulInvite)
        try await bobEngine.addContact(from: aliceInvite)
        try await aliceEngine.addContact(from: paulInvite)
        try await aliceEngine.addContact(from: bobInvite)

        // Meeting Bob once gives Alice his prekey.
        #expect(try await eventually {
            try await aliceStore.contacts().first { $0.id == bob.identity.publicKey }?.prekeys.count == 1
        })
        let prekey = try #require(try await aliceStore.contacts().first { $0.id == bob.identity.publicKey }?.prekeys.first)
        #expect(prekey.isValid(for: bob.identity.publicKey))
        let bobPrekeys = try await bobStore.myPrekeys().map(\.publicKey)
        #expect(bobPrekeys == [prekey.publicKey], "Bob keeps \(bobPrekeys.count) prekeys")
        #expect(try await eventually { await aliceEngine.onlineContacts.contains(paul.identity.publicKey) })

        // Bob goes away; the message travels by Paul, sealed to the prekey.
        await bobEngine.stop()
        #expect(try await eventually { await !aliceEngine.onlineContacts.contains(bob.identity.publicKey) })
        let sent = try await aliceEngine.send("Sealed to a prekey", to: bob.identity.publicKey)
        #expect(try await eventually { try await aliceEngine.message(id: sent.id)?.status == .viaRelay })
        await aliceEngine.stop()

        let bobAgain = Engine(store: bobStore)
        // Bob comes back on his usual port, as the app does; Paul, holding an envelope for him, keeps dialing.
        try await bobAgain.start(account: bob, port: bobPort, bonjour: false, portMapping: false)
        defer { Task { await bobAgain.stop() } }
        await bobAgain.connect(to: paul.identity.publicKey)
        let received = try await eventually {
            try await bobAgain.messages(with: alice.identity.publicKey).contains { $0.id == sent.id }
        }
        let held = try await paulStore.heldRelays(for: bob.identity.publicKey, now: .now).count
        let online = await bobAgain.onlineContacts.contains(paul.identity.publicKey)
        #expect(received, "Paul still holds \(held) envelopes; Bob online with Paul: \(online)")
    }
}

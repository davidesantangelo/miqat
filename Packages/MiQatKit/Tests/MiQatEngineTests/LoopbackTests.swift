import Foundation
import MiQatCore
import MiQatCrypto
import MiQatEngine
import MiQatStore
import Testing

/// Two engines on this Mac talking over 127.0.0.1, end to end through Noise.
@Suite(.serialized) struct LoopbackTests {
    func makeAccount(_ name: String) throws -> LocalAccount {
        try AccountStore(secrets: InMemorySecretStore()).create(displayName: name).account
    }

    func waitUntil(timeout: Duration = .seconds(20), _ condition: () async throws -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if try await condition() { return true }
            try await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    @Test func messageTravelsAndIsAcknowledged() async throws {
        let alice = try makeAccount("Alice"), bob = try makeAccount("Bob")
        let aliceEngine = Engine(store: InMemoryStore()), bobEngine = Engine(store: InMemoryStore())
        defer { Task { await aliceEngine.stop(); await bobEngine.stop() } }

        let alicePort = try await aliceEngine.start(account: alice, bonjour: false, portMapping: false)
        try await bobEngine.start(account: bob, bonjour: false, portMapping: false)

        // Bob opens Alice's invite, which points at her loopback port.
        let invite = try alice.invite(endpoints: [Endpoint(host: "127.0.0.1", port: alicePort, kind: .lan)])
        try await bobEngine.addContact(from: Invite.parse(invite.link))
        try await bobEngine.send("Ciao Alice", to: alice.identity.publicKey)

        // Alice accepts Bob as a contact on first contact and receives the message.
        let received = try await waitUntil {
            try await aliceEngine.messages(with: bob.identity.publicKey).contains { $0.text == "Ciao Alice" }
        }
        #expect(received)
        let aliceContacts = try await aliceEngine.contacts()
        #expect(aliceContacts.map(\.displayName) == ["Bob"])

        // Bob's copy turns from pending to delivered when Alice's ack arrives.
        let acked = try await waitUntil {
            try await bobEngine.messages(with: alice.identity.publicKey).first?.status == .delivered
        }
        #expect(acked)

        // Alice answers over the same channel.
        try await aliceEngine.send("Ciao Bob", to: bob.identity.publicKey)
        let reply = try await waitUntil {
            try await bobEngine.messages(with: alice.identity.publicKey).contains { $0.text == "Ciao Bob" }
        }
        #expect(reply)

        // Each side sends a signed address record on connect, and the other applies it.
        let learned = try await waitUntil {
            let bobSees = try await bobEngine.contacts().first?.addressSequence ?? 0
            let aliceSees = try await aliceEngine.contacts().first?.addressSequence ?? 0
            return bobSees > 0 && aliceSees > 0
        }
        #expect(learned)
        let aliceForBob = try await bobEngine.contacts().first
        #expect(aliceForBob?.endpoints.contains(Endpoint(host: "127.0.0.1", port: alicePort, kind: .lan)) == true)
    }

    @Test func messagesQueuedOfflineAreDeliveredWhenPeerComesOnline() async throws {
        let alice = try makeAccount("Alice"), bob = try makeAccount("Bob")
        let aliceEngine = Engine(store: InMemoryStore()), bobEngine = Engine(store: InMemoryStore())
        defer { Task { await aliceEngine.stop(); await bobEngine.stop() } }

        // Bob knows Alice's port in advance but Alice is not listening yet.
        let port = UInt16.random(in: 50000...60000)
        let invite = try alice.invite(endpoints: [Endpoint(host: "127.0.0.1", port: port, kind: .lan)])
        try await bobEngine.start(account: bob, bonjour: false, portMapping: false)
        try await bobEngine.addContact(from: Invite.parse(invite.link))
        try await bobEngine.send("Sent while you were away", to: alice.identity.publicKey)

        // Bob's engine keeps retrying with backoff and delivers once Alice is up.
        try await Task.sleep(for: .seconds(1))
        try await aliceEngine.start(account: alice, port: port, bonjour: false, portMapping: false)

        let received = try await waitUntil {
            try await aliceEngine.messages(with: bob.identity.publicKey).contains { $0.text == "Sent while you were away" }
        }
        #expect(received)
    }
}

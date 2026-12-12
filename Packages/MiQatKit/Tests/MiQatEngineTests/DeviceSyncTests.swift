import Foundation
import MiQatCore
import MiQatCrypto
import MiQatEngine
import MiQatStore
import Testing

/// Alice on two Macs (same recovery key, different device keys) and Bob, over loopback.
@Suite(.serialized) struct DeviceSyncTests {
    func eventually(_ condition: () async throws -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            if try await condition() { return true }
            try await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    @Test func secondMacCatchesUpAndStaysInStep() async throws {
        let (alice1, key) = try AccountStore(secrets: InMemorySecretStore()).create(displayName: "Alice")
        let alice2 = try AccountStore(secrets: InMemorySecretStore()).restore(recoveryKey: key, displayName: "Alice")
        #expect(alice1.identity.publicKey == alice2.identity.publicKey)
        let bob = try AccountStore(secrets: InMemorySecretStore()).create(displayName: "Bob").account

        let mac1 = Engine(store: try SQLiteStore.inMemory())
        let mac2 = Engine(store: try SQLiteStore.inMemory())
        let bobEngine = Engine(store: try SQLiteStore.inMemory())
        defer { Task { await mac1.stop(); await mac2.stop(); await bobEngine.stop() } }

        let port1 = try await mac1.start(account: alice1, bonjour: false, portMapping: false)
        let bobPort = try await bobEngine.start(account: bob, bonjour: false, portMapping: false)

        // Bob talks to Alice's first Mac.
        let aliceInvite = try alice1.invite(endpoints: [Endpoint(host: "127.0.0.1", port: port1, kind: .lan)])
        try await bobEngine.addContact(from: Invite.parse(aliceInvite.link))
        let hello = try await bobEngine.send("Hello Alice", to: alice1.identity.publicKey)
        #expect(try await eventually {
            try await mac1.messages(with: bob.identity.publicKey).contains { $0.id == hello.id }
        })

        // Alice signs in on a second Mac and opens Bob's invite. Bob tells it about her first Mac.
        try await mac2.start(account: alice2, bonjour: false, portMapping: false)
        let bobInvite = try bob.invite(endpoints: [Endpoint(host: "127.0.0.1", port: bobPort, kind: .lan)])
        try await mac2.addContact(from: Invite.parse(bobInvite.link))

        // The second Mac gets the history it missed.
        #expect(try await eventually {
            try await mac2.messages(with: bob.identity.publicKey).contains { $0.id == hello.id }
        })

        // A message sent from the second Mac reaches Bob and shows up on the first Mac too.
        let reply = try await mac2.send("Hi Bob, from my laptop", to: bob.identity.publicKey)
        #expect(try await eventually {
            try await bobEngine.messages(with: alice1.identity.publicKey).contains { $0.id == reply.id }
        })
        #expect(try await eventually {
            try await mac1.messages(with: bob.identity.publicKey).first { $0.id == reply.id }?.status == .delivered
        })

        // Reading on one Mac clears the unread badge on the other.
        try await mac1.markRead(bob.identity.publicKey)
        #expect(try await eventually {
            try await mac2.unreadCounts()[bob.identity.publicKey] == nil
        })

        // My own identity never shows up as a contact.
        let visible = try await mac2.contacts().filter { !$0.isGroupOnly }
        #expect(visible.map(\.id) == [bob.identity.publicKey])
    }
}

@Suite struct MessageMergeTests {
    let alice = IdentityKey(rawValue: Data(repeating: 1, count: 32))

    @Test func mergeKeepsFurthestStateAndLatestEdit() {
        let original = Message(contact: alice, direction: .outgoing, text: "v1", lamport: 1, status: .pending)
        var delivered = original
        delivered.status = .delivered
        var edited = original
        edited.text = "v2"
        edited.editedAt = Date(timeIntervalSince1970: 100)

        let a = delivered.merged(with: edited)
        #expect(a.status == .delivered)
        #expect(a.text == "v2")
        #expect(a.merged(with: original) == a)

        var deleted = original
        deleted.isDeleted = true
        #expect(a.merged(with: deleted).isDeleted)
        #expect(a.merged(with: deleted).text.isEmpty)
    }
}

import Foundation
import MiQatCore
import MiQatCrypto
import MiQatEngine
import MiQatStore
import Testing

/// Three engines over loopback: Alice creates a group with Bob and Carol, who don't know each other.
@Suite(.serialized) struct GroupTests {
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

    @Test func groupMessagesReachMembersWhoAreNotContacts() async throws {
        let alice = try account("Alice"), bob = try account("Bob"), carol = try account("Carol")
        let aliceEngine = Engine(store: try SQLiteStore.inMemory())
        let bobEngine = Engine(store: try SQLiteStore.inMemory())
        let carolStore = try SQLiteStore.inMemory()
        let carolEngine = Engine(store: carolStore)
        defer { Task { await aliceEngine.stop(); await bobEngine.stop() } }

        let alicePort = try await aliceEngine.start(account: alice, bonjour: false, portMapping: false)
        try await bobEngine.start(account: bob, bonjour: false, portMapping: false)
        try await carolEngine.start(account: carol, bonjour: false, portMapping: false)

        // Bob and Carol each open Alice's invite; Alice learns them when they connect.
        let invite = try alice.invite(endpoints: [Endpoint(host: "127.0.0.1", port: alicePort, kind: .lan)])
        try await bobEngine.addContact(from: Invite.parse(invite.link))
        try await carolEngine.addContact(from: Invite.parse(invite.link))
        try await bobEngine.send("hi", to: alice.identity.publicKey)
        try await carolEngine.send("hi", to: alice.identity.publicKey)
        #expect(try await eventually {
            let known = try await aliceEngine.contacts()
            return known.count == 2 && known.allSatisfy { $0.addressSequence > 0 }
        })

        // Bob and Carol learn each other from Alice's signed group chain.
        let group = try await aliceEngine.createGroup(name: "Weekend",
                                                      members: [bob.identity.publicKey, carol.identity.publicKey])
        #expect(try await eventually {
            let bobHas = await bobEngine.group(group.id) != nil
            let carolHas = await carolEngine.group(group.id) != nil
            return bobHas && carolHas
        })
        let bobsCarol = try await bobEngine.contacts().first { $0.id == carol.identity.publicKey }
        #expect(bobsCarol?.isGroupOnly == true)

        // Bob writes to the group: Alice and Carol both receive it.
        let sent = try await bobEngine.send("Pizza on Saturday?", toGroup: group.id)
        #expect(try await eventually {
            let a = try await aliceEngine.messages(inGroup: group.id, limit: 10)
            let c = try await carolEngine.messages(inGroup: group.id, limit: 10)
            return a.contains { $0.id == sent.id } && c.contains { $0.id == sent.id }
        })
        #expect(try await eventually {
            try await bobEngine.messages(inGroup: group.id, limit: 10).first?.status == .delivered
        })
        // Group messages stay out of the one-to-one chat.
        #expect(try await aliceEngine.messages(with: bob.identity.publicKey).allSatisfy { $0.group == nil })
        #expect(try await aliceEngine.groupUnreadCounts()[group.id] == 1)

        // Carol goes offline; Bob's next message waits in his outbox and arrives when she is back.
        await carolEngine.stop()
        try await Task.sleep(for: .milliseconds(300))
        let queued = try await bobEngine.send("Still on?", toGroup: group.id)
        try await Task.sleep(for: .milliseconds(500))
        let restarted = Engine(store: carolStore)
        // Any port: Carol dials her contacts on start, and Bob flushes his outbox to her.
        try await restarted.start(account: carol, bonjour: false, portMapping: false)
        defer { Task { await restarted.stop() } }
        #expect(try await eventually {
            try await restarted.messages(inGroup: group.id, limit: 10).contains { $0.id == queued.id }
        })
        _ = sent
    }

    @Test func removedMembersStopReceiving() async throws {
        let alice = try account("Alice"), bob = try account("Bob")
        let aliceEngine = Engine(store: try SQLiteStore.inMemory())
        let bobEngine = Engine(store: try SQLiteStore.inMemory())
        defer { Task { await aliceEngine.stop(); await bobEngine.stop() } }
        let alicePort = try await aliceEngine.start(account: alice, bonjour: false, portMapping: false)
        try await bobEngine.start(account: bob, bonjour: false, portMapping: false)
        let invite = try alice.invite(endpoints: [Endpoint(host: "127.0.0.1", port: alicePort, kind: .lan)])
        try await bobEngine.addContact(from: Invite.parse(invite.link))
        try await bobEngine.send("hi", to: alice.identity.publicKey)
        #expect(try await eventually { try await !aliceEngine.contacts().isEmpty })

        let group = try await aliceEngine.createGroup(name: "Club", members: [bob.identity.publicKey])
        #expect(try await eventually { await bobEngine.group(group.id) != nil })
        try await aliceEngine.removeMember(bob.identity.publicKey, from: group.id)
        #expect(try await eventually {
            await bobEngine.group(group.id).map { !$0.isMember(bob.identity.publicKey) } ?? false
        })
        await #expect(throws: GroupError.notAMember) {
            try await bobEngine.send("let me in", toGroup: group.id)
        }
    }
}

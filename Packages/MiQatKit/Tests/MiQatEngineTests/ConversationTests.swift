import Foundation
import MiQatCore
import MiQatCrypto
import MiQatEngine
import MiQatStore
import Testing

/// Replies, reactions, edits, deletes and read receipts between two engines over loopback.
@Suite(.serialized) struct ConversationTests {
    struct Pair {
        let alice: LocalAccount, bob: LocalAccount
        let aliceEngine: Engine, bobEngine: Engine
        var aliceID: IdentityKey { alice.identity.publicKey }
        var bobID: IdentityKey { bob.identity.publicKey }
    }

    func connectedPair() async throws -> Pair {
        let alice = try AccountStore(secrets: InMemorySecretStore()).create(displayName: "Alice").account
        let bob = try AccountStore(secrets: InMemorySecretStore()).create(displayName: "Bob").account
        let aliceEngine = Engine(store: try SQLiteStore.inMemory())
        let bobEngine = Engine(store: try SQLiteStore.inMemory())
        let port = try await aliceEngine.start(account: alice, bonjour: false, portMapping: false)
        try await bobEngine.start(account: bob, bonjour: false, portMapping: false)
        let invite = try alice.invite(endpoints: [Endpoint(host: "127.0.0.1", port: port, kind: .lan)])
        try await bobEngine.addContact(from: Invite.parse(invite.link))
        return Pair(alice: alice, bob: bob, aliceEngine: aliceEngine, bobEngine: bobEngine)
    }

    func eventually(_ condition: () async throws -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            if try await condition() { return true }
            try await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    @Test func fullConversation() async throws {
        let p = try await connectedPair()
        defer { Task { await p.aliceEngine.stop(); await p.bobEngine.stop() } }

        // Bob writes; Alice gets it unread.
        let first = try await p.bobEngine.send("Hi Alice", to: p.aliceID)
        #expect(try await eventually { try await p.aliceEngine.unreadCounts()[p.bobID] == 1 })

        // Alice replies to it.
        let reply = try await p.aliceEngine.send("Hi Bob!", to: p.bobID, replyTo: first.id)
        #expect(try await eventually {
            try await p.bobEngine.message(id: reply.id)?.replyTo == first.id
        })

        // Alice reads Bob's message: Bob sees it as read.
        try await p.aliceEngine.markRead(p.bobID)
        #expect(try await p.aliceEngine.unreadCounts()[p.bobID] == nil)
        #expect(try await eventually { try await p.bobEngine.message(id: first.id)?.status == .read })

        // Alice reacts to Bob's message.
        try await p.aliceEngine.toggleReaction("❤️", on: first.id)
        #expect(try await eventually {
            try await p.bobEngine.message(id: first.id)?.reactions == [Reaction(emoji: "❤️", sender: p.aliceID)]
        })

        // Bob edits it.
        try await p.bobEngine.edit(first.id, text: "Hi Alice, how are you?")
        #expect(try await eventually {
            let m = try await p.aliceEngine.message(id: first.id)
            return m?.text == "Hi Alice, how are you?" && m?.editedAt != nil
        })

        // Bob deletes it for everyone.
        try await p.bobEngine.delete(first.id)
        #expect(try await eventually { try await p.aliceEngine.message(id: first.id)?.isDeleted == true })

        // Search on Alice's Mac finds her reply but not the deleted message.
        #expect(try await p.aliceEngine.search("bob").map(\.id) == [reply.id])
        #expect(try await p.aliceEngine.search("alice").isEmpty)
    }

    @Test func onlyTheAuthorCanEdit() async throws {
        let p = try await connectedPair()
        defer { Task { await p.aliceEngine.stop(); await p.bobEngine.stop() } }
        let mine = try await p.bobEngine.send("original", to: p.aliceID)
        #expect(try await eventually { try await p.aliceEngine.message(id: mine.id) != nil })

        // Alice cannot edit Bob's message: edit() ignores incoming messages.
        try await p.aliceEngine.edit(mine.id, text: "tampered")
        #expect(try await p.aliceEngine.message(id: mine.id)?.text == "original")
    }

    @Test func newMessagesFollowStoredHistoryAfterRestart() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("miqat.sqlite").path
        let alice = try AccountStore(secrets: InMemorySecretStore()).create(displayName: "Alice").account
        let bob = IdentityKey(rawValue: Data(repeating: 2, count: 32))
        let previous = Message(contact: bob, direction: .incoming, text: "before restart", lamport: 90)
        try await SQLiteStore(path: path).save(previous)

        let first = Engine(store: try SQLiteStore(path: path))
        try await first.start(account: alice, bonjour: false, portMapping: false)
        let group = try await first.createGroup(name: "Notes", members: [])
        let groupMessage = try await first.send("group note", toGroup: group.id)
        await first.stop()
        #expect(groupMessage.lamport > previous.lamport)

        let second = Engine(store: try SQLiteStore(path: path))
        // A direct message can be queued before the listener starts.
        let direct = try await second.send("back online", to: bob)
        #expect(direct.lamport > groupMessage.lamport)
        #expect(try await second.messages(with: bob, limit: 1).first?.id == direct.id)
    }
}

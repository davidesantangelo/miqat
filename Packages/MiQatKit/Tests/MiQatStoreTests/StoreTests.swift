import Foundation
import MiQatCore
import Testing
@testable import MiQatStore

/// The same behaviour is checked on the SQLite store and on the in-memory store.
@Suite struct StoreTests {
    static func stores() throws -> [any MessageStore] {
        [try SQLiteStore.inMemory(), InMemoryStore()]
    }

    let alice = IdentityKey(rawValue: Data(repeating: 1, count: 32))
    let bob = IdentityKey(rawValue: Data(repeating: 2, count: 32))

    @Test(arguments: try stores())
    func contactsMergeDeviceKeys(store: any MessageStore) async throws {
        try await store.save(Contact(id: alice, displayName: "Alice", deviceKeys: [Data([1])]))
        try await store.save(Contact(id: alice, displayName: "Alice", deviceKeys: [Data([2])], isVerified: true))
        let contacts = try await store.contacts()
        #expect(contacts.count == 1)
        #expect(contacts.first?.deviceKeys == [Data([1]), Data([2])])
        #expect(contacts.first?.isVerified == true)
    }

    @Test(arguments: try stores())
    func messagesRoundTripWithAllFields(store: any MessageStore) async throws {
        let reply = UUID()
        var message = Message(contact: alice, direction: .incoming, text: "hello", lamport: 7,
                              status: .delivered, replyTo: reply, isUnread: true)
        _ = message.toggleReaction("👍", from: bob)
        try await store.save(message)

        let loaded = try #require(try await store.message(id: message.id))
        #expect(loaded.text == "hello")
        #expect(loaded.replyTo == reply)
        #expect(loaded.reactions == [Reaction(emoji: "👍", sender: bob)])
        #expect(loaded.isUnread)
        #expect(try await store.unreadCounts()[alice] == 1)

        message.text = "hello again"
        message.editedAt = Date(timeIntervalSince1970: 1_800_000_000)
        message.isUnread = false
        try await store.save(message)
        let updated = try await store.messages(with: alice)
        #expect(updated.count == 1)
        #expect(updated.first?.text == "hello again")
        #expect(updated.first?.editedAt == message.editedAt)
        #expect(try await store.unreadCounts()[alice] == nil)
    }

    @Test(arguments: try stores())
    func messagesAreOrderedByLamport(store: any MessageStore) async throws {
        for (lamport, text) in [(3, "c"), (1, "a"), (2, "b")] {
            try await store.save(Message(contact: alice, direction: .incoming, text: text, lamport: UInt64(lamport)))
        }
        #expect(try await store.messages(with: alice).map(\.text) == ["a", "b", "c"])
    }

    @Test(arguments: try stores())
    func searchMatchesWordPrefixesAndSkipsDeleted(store: any MessageStore) async throws {
        try await store.save(Message(contact: alice, direction: .incoming, text: "Peer-to-peer messaging rocks", lamport: 1))
        try await store.save(Message(contact: bob, direction: .outgoing, text: "Lunch at noon?", lamport: 2))
        var gone = Message(contact: bob, direction: .outgoing, text: "messaging secret", lamport: 3)
        try await store.save(gone)
        gone.isDeleted = true
        gone.text = ""
        try await store.save(gone)

        #expect(try await store.search("messag").map(\.text) == ["Peer-to-peer messaging rocks"])
        #expect(try await store.search("peer rocks").count == 1)
        #expect(try await store.search("lunch").map(\.contact) == [bob])
        #expect(try await store.search("\" OR *").isEmpty)
        #expect(try await store.search("").isEmpty)
    }

    @Test(arguments: try stores())
    func outboxEnqueueAndRemove(store: any MessageStore) async throws {
        let a = OutboxItem(id: UUID(), contact: alice, payload: Data([1]))
        let b = OutboxItem(id: UUID(), contact: alice, payload: Data([2]))
        try await store.enqueue(a)
        try await store.enqueue(b)
        #expect(try await store.outbox(for: alice).count == 2)
        try await store.removeOutbox(ids: [a.id])
        #expect(try await store.outbox(for: alice).map(\.id) == [b.id])
        #expect(try await store.outbox(for: bob).isEmpty)
    }
}

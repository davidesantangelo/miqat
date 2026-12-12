import Foundation
import GRDB
import MiQatCore
import Testing
@testable import MiQatStore

/// Paging, indexed queries and the search index, on both stores, plus a time budget for large chats.
@Suite struct PagingTests {
    static func stores() throws -> [any MessageStore] {
        [try SQLiteStore.inMemory(), InMemoryStore()]
    }

    let alice = IdentityKey(rawValue: Data(repeating: 1, count: 32))
    let bob = IdentityKey(rawValue: Data(repeating: 2, count: 32))

    func fill(_ store: any MessageStore, count: Int) async throws {
        for i in 1...count {
            try await store.save(Message(contact: alice, direction: i.isMultiple(of: 2) ? .outgoing : .incoming,
                                         text: "message \(i)", sentAt: Date(timeIntervalSince1970: Double(i)),
                                         lamport: UInt64(i), status: .delivered))
        }
    }

    @Test(arguments: try stores())
    func pagesWalkBackwardsWithoutGapsOrOverlap(store: any MessageStore) async throws {
        try await fill(store, count: 25)
        let newest = try await store.messages(with: alice, limit: 10, before: nil)
        #expect(newest.map(\.lamport) == Array(16...25))
        let older = try await store.messages(with: alice, limit: 10, before: newest.first)
        #expect(older.map(\.lamport) == Array(6...15))
        let oldest = try await store.messages(with: alice, limit: 10, before: older.first)
        #expect(oldest.map(\.lamport) == Array(1...5))
        #expect(try await store.messages(with: bob, limit: 10, before: nil).isEmpty)
    }

    @Test(arguments: try stores())
    func tiedMessagesRemainReachableAcrossPages(store: any MessageStore) async throws {
        let group = UUID()
        let sentAt = Date(timeIntervalSince1970: 100)
        for chat: UUID? in [nil, group] {
            let messages = (1...5).map { number in
                Message(contact: alice, group: chat, direction: .incoming, text: "message \(number)",
                        sentAt: sentAt, lamport: 42)
            }
            for message in messages { try await store.save(message) }
            let expected = messages.sorted { $0.id.uuidString < $1.id.uuidString }.map(\.id)
            var ids: [UUID] = []
            var cursor: Message?
            for _ in 0..<4 {
                let page: [Message]
                if let chat {
                    page = try await store.messages(inGroup: chat, limit: 2, before: cursor)
                } else {
                    page = try await store.messages(with: alice, limit: 2, before: cursor)
                }
                guard let oldest = page.first else { break }
                ids.insert(contentsOf: page.map(\.id), at: 0)
                cursor = oldest
            }
            #expect(ids == expected)
        }
    }

    @Test(arguments: try stores())
    func pendingAndUnreadQueries(store: any MessageStore) async throws {
        let pending = Message(contact: alice, direction: .outgoing, text: "waiting", lamport: 1)
        let deletedPending = Message(contact: alice, direction: .outgoing, text: "", lamport: 2, isDeleted: true)
        let delivered = Message(contact: alice, direction: .outgoing, text: "done", lamport: 3, status: .delivered)
        let unread = Message(contact: alice, direction: .incoming, text: "new", lamport: 4, status: .delivered,
                             isUnread: true)
        let otherChat = Message(contact: bob, direction: .incoming, text: "hi", lamport: 5, status: .delivered,
                                isUnread: true)
        for message in [pending, deletedPending, delivered, unread, otherChat] { try await store.save(message) }

        #expect(try await store.pendingMessages(to: alice).map(\.id) == [pending.id])
        #expect(try await store.markAllRead(with: alice) == [unread.id])
        #expect(try await store.markAllRead(with: alice).isEmpty)
        #expect(try await store.message(id: unread.id)?.isUnread == false)
        #expect(try await store.unreadCounts() == [bob: 1])
    }

    @Test(arguments: try stores())
    func searchFollowsEditsDeletesAndStatusChanges(store: any MessageStore) async throws {
        var message = Message(contact: alice, direction: .outgoing, text: "the quick fox", lamport: 1)
        try await store.save(message)
        message.status = .delivered
        try await store.save(message)
        #expect(try await store.search("quick").map(\.id) == [message.id])
        #expect(try await store.search("quick").first?.status == .delivered)

        message.text = "the slow turtle"
        try await store.save(message)
        #expect(try await store.search("quick").isEmpty)
        #expect(try await store.search("turtle").map(\.id) == [message.id])

        message.isDeleted = true
        message.text = ""
        try await store.save(message)
        #expect(try await store.search("turtle").isEmpty)
    }

    @Test func migrationMovesExistingMessagesIntoTheNewSearchIndex() async throws {
        let queue = try DatabaseQueue()
        try SQLiteStore.migrator.migrate(queue, upTo: "v2-address-sequence")
        try await queue.write { db in
            try db.execute(sql: """
                INSERT INTO message (id, contact, direction, text, sentAt, lamport, status)
                VALUES (?, ?, 'incoming', 'carried over from version two', 1, 1, 'delivered')
                """, arguments: [UUID().uuidString, Data(repeating: 1, count: 32)])
        }
        let store = try SQLiteStore(queue: queue)
        #expect(try await store.search("carried").count == 1)
    }

    /// A long chat must open fast: the cost of a page may not grow with the size of the history.
    @Test func largeChatStaysWithinTimeBudget() async throws {
        let store = try SQLiteStore.inMemory()
        try await fill(store, count: 5_000)
        let clock = ContinuousClock()

        var page: [Message] = []
        let pageTime = try await clock.measure {
            page = try await store.messages(with: alice, limit: 60, before: nil)
        }
        #expect(page.count == 60)
        #expect(pageTime < .milliseconds(50), "newest page took \(pageTime)")

        let olderTime = try await clock.measure {
            _ = try await store.messages(with: alice, limit: 60, before: page.first)
        }
        #expect(olderTime < .milliseconds(50), "older page took \(olderTime)")

        let pendingTime = try await clock.measure { _ = try await store.pendingMessages(to: alice) }
        #expect(pendingTime < .milliseconds(20), "pending query took \(pendingTime)")

        var hits: [Message] = []
        let searchTime = try await clock.measure { hits = try await store.search("message 4999") }
        #expect(hits.contains { $0.text == "message 4999" })
        #expect(searchTime < .milliseconds(100), "search took \(searchTime)")

        // A status change on an old message must not cost an index rewrite.
        var old = try #require(try await store.message(id: page[0].id))
        old.status = .read
        let saveTime = try await clock.measure { try await store.save(old) }
        #expect(saveTime < .milliseconds(20), "status update took \(saveTime)")
    }

    /// The app's database is a WAL pool on disk: it persists across reopenings.
    @Test func fileDatabaseSurvivesReopening() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("miqat-\(UUID()).sqlite").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let message = Message(contact: alice, direction: .incoming, text: "kept", lamport: 1, status: .delivered)
        do {
            let store = try SQLiteStore(path: path)
            try await store.save(message)
        }
        let reopened = try SQLiteStore(path: path)
        #expect(try await reopened.message(id: message.id)?.text == "kept")
        #expect(try await reopened.search("kept").map(\.id) == [message.id])
    }
}

import Foundation
import GRDB
import MiQatCore
import Testing
@testable import MiQatStore

@Suite struct SyncSourceTests {
    @Test func syncOriginSurvivesProgressButNotLocalChanges() async throws {
        let device = Data(repeating: 7, count: 32)
        let sender = IdentityKey(rawValue: Data(count: 32))
        var file = Attachment(name: "test.txt", size: 123, sha256: Data(count: 32), type: "public.data", received: 0)
        let message = Message(contact: sender, direction: .incoming, text: "hello", lamport: 3, status: .delivered,
                              isUnread: true, attachment: file)
        let stores: [any MessageStore] = [InMemoryStore(), try SQLiteStore.inMemory()]
        for store in stores {
            try await store.save(message, syncedFrom: device)
            let before = try #require(try await store.changes(after: 0, limit: 10).first)
            #expect(before.sourceDevice == device)
            file.received = 123
            try await store.updateProgress(file, for: message.id)
            #expect(try await store.changes(after: 0, limit: 10) == [before])
            #expect(try await store.message(id: message.id)?.attachment?.isComplete == true)
            #expect(try await store.pendingAttachments().isEmpty)

            _ = try await store.markAllRead(with: sender)
            let next = try #require(try await store.changes(after: before.seq, limit: 10).first)
            #expect(next.sourceDevice == nil)
            try await store.save(message, syncedFrom: device)
            try await store.save(message)
            #expect(try await store.changes(after: next.seq, limit: 10).first?.sourceDevice == nil)
        }
    }

    @Test func migrationKeepsLocalChanges() async throws {
        let queue = try DatabaseQueue()
        try SQLiteStore.migrator.migrate(queue, upTo: "v10-message-order")
        try await queue.write { db in
            try db.execute(sql: "INSERT INTO changeLog (kind, key) VALUES ('m', 'existing')")
        }
        let store = try SQLiteStore(queue: queue)
        let change = try #require(try await store.changes(after: 0, limit: 1).first)
        #expect(change.sourceDevice == nil && change.key == "existing")
    }
}

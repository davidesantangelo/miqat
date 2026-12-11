import Foundation
import GRDB
import MiQatCore

/// SQLite persistence through GRDB, with an FTS5 index for search.
public final class SQLiteStore: MessageStore, Sendable {
    private let queue: DatabaseQueue

    /// Opens (or creates) the database file at `path`.
    public convenience init(path: String) throws {
        try self.init(queue: DatabaseQueue(path: path))
    }

    /// A throwaway in-memory database, for tests and previews.
    public static func inMemory() throws -> SQLiteStore {
        try SQLiteStore(queue: DatabaseQueue())
    }

    init(queue: DatabaseQueue) throws {
        self.queue = queue
        try Self.migrator.migrate(queue)
    }

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.execute(sql: """
                CREATE TABLE contact (
                    id BLOB PRIMARY KEY NOT NULL,
                    displayName TEXT NOT NULL,
                    endpoints TEXT NOT NULL,
                    deviceKeys TEXT NOT NULL,
                    isVerified BOOLEAN NOT NULL DEFAULT 0
                );
                CREATE TABLE message (
                    id TEXT PRIMARY KEY NOT NULL,
                    contact BLOB NOT NULL,
                    direction TEXT NOT NULL,
                    text TEXT NOT NULL,
                    sentAt DOUBLE NOT NULL,
                    lamport INTEGER NOT NULL,
                    status TEXT NOT NULL,
                    replyTo TEXT,
                    editedAt DOUBLE,
                    isDeleted BOOLEAN NOT NULL DEFAULT 0,
                    isUnread BOOLEAN NOT NULL DEFAULT 0,
                    reactions TEXT NOT NULL DEFAULT '[]'
                );
                CREATE INDEX message_contact ON message(contact, lamport);
                CREATE TABLE outbox (
                    id TEXT PRIMARY KEY NOT NULL,
                    contact BLOB NOT NULL,
                    payload BLOB NOT NULL,
                    createdAt DOUBLE NOT NULL
                );
                CREATE VIRTUAL TABLE message_fts USING fts5(messageId UNINDEXED, text);
                """)
        }
        migrator.registerMigration("v2-address-sequence") { db in
            try db.execute(sql: "ALTER TABLE contact ADD COLUMN addressSequence INTEGER NOT NULL DEFAULT 0")
        }
        migrator.registerMigration("v3-performance") { db in
            // The FTS row shares the message's rowid, so updates and deletes are indexed lookups
            // instead of a scan of the whole index.
            try db.execute(sql: """
                DROP TABLE message_fts;
                CREATE VIRTUAL TABLE message_fts USING fts5(text);
                INSERT INTO message_fts (rowid, text) SELECT rowid, text FROM message WHERE isDeleted = 0;
                CREATE INDEX message_unread ON message(contact) WHERE isUnread = 1;
                CREATE INDEX message_pending ON message(contact) WHERE direction = 'outgoing' AND status = 'pending';
                CREATE INDEX outbox_contact ON outbox(contact, createdAt);
                """)
        }
        return migrator
    }

    // MARK: JSON columns

    private static func json<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ string: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(string.utf8))
    }

    // MARK: Contacts

    public func contacts() async throws -> [Contact] {
        try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM contact ORDER BY displayName COLLATE NOCASE").map(Self.contact)
        }
    }

    public func save(_ contact: Contact) async throws {
        try await queue.write { db in
            let existing = try Row.fetchOne(db, sql: "SELECT * FROM contact WHERE id = ?",
                                            arguments: [contact.id.rawValue]).map(Self.contact)
            let merged = existing?.merged(with: contact) ?? contact
            try db.execute(sql: """
                INSERT OR REPLACE INTO contact (id, displayName, endpoints, deviceKeys, isVerified, addressSequence)
                VALUES (?, ?, ?, ?, ?, ?)
                """, arguments: [merged.id.rawValue, merged.displayName, try Self.json(merged.endpoints),
                                 try Self.json(merged.deviceKeys), merged.isVerified,
                                 Int64(bitPattern: merged.addressSequence)])
        }
    }

    private static func contact(_ row: Row) throws -> Contact {
        let sequence: Int64 = row["addressSequence"]
        return Contact(
            id: IdentityKey(rawValue: row["id"]),
            displayName: row["displayName"],
            endpoints: try decode([Endpoint].self, row["endpoints"]),
            deviceKeys: try decode([Data].self, row["deviceKeys"]),
            isVerified: row["isVerified"],
            addressSequence: UInt64(bitPattern: sequence)
        )
    }

    // MARK: Messages

    public func messages(with contact: IdentityKey) async throws -> [Message] {
        try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM message WHERE contact = ? ORDER BY lamport, sentAt",
                             arguments: [contact.rawValue]).map(Self.message)
        }
    }

    public func messages(with contact: IdentityKey, limit: Int, before: Message?) async throws -> [Message] {
        try await queue.read { db in
            let rows: [Row]
            if let before {
                rows = try Row.fetchAll(db, sql: """
                    SELECT * FROM message
                    WHERE contact = ? AND (lamport < ? OR (lamport = ? AND sentAt < ?))
                    ORDER BY lamport DESC, sentAt DESC LIMIT ?
                    """, arguments: [contact.rawValue, Int64(bitPattern: before.lamport),
                                     Int64(bitPattern: before.lamport), before.sentAt.timeIntervalSince1970, limit])
            } else {
                rows = try Row.fetchAll(db, sql: """
                    SELECT * FROM message WHERE contact = ? ORDER BY lamport DESC, sentAt DESC LIMIT ?
                    """, arguments: [contact.rawValue, limit])
            }
            return try rows.reversed().map(Self.message)
        }
    }

    public func pendingMessages(to contact: IdentityKey) async throws -> [Message] {
        try await queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM message
                WHERE contact = ? AND direction = 'outgoing' AND status = 'pending' AND isDeleted = 0
                ORDER BY lamport, sentAt
                """, arguments: [contact.rawValue]).map(Self.message)
        }
    }

    public func markAllRead(with contact: IdentityKey) async throws -> [UUID] {
        try await queue.write { db in
            let ids = try String.fetchAll(db, sql: "SELECT id FROM message WHERE contact = ? AND isUnread = 1",
                                          arguments: [contact.rawValue])
            try db.execute(sql: "UPDATE message SET isUnread = 0 WHERE contact = ? AND isUnread = 1",
                           arguments: [contact.rawValue])
            return ids.compactMap(UUID.init(uuidString:))
        }
    }

    public func message(id: UUID) async throws -> Message? {
        try await queue.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM message WHERE id = ?", arguments: [id.uuidString])
                .map(Self.message)
        }
    }

    public func save(_ message: Message) async throws {
        try await queue.write { db in
            let previous = try Row.fetchOne(db, sql: "SELECT text, isDeleted FROM message WHERE id = ?",
                                            arguments: [message.id.uuidString])
            // An upsert keeps the rowid, which the FTS row shares.
            try db.execute(sql: """
                INSERT INTO message
                    (id, contact, direction, text, sentAt, lamport, status, replyTo, editedAt,
                     isDeleted, isUnread, reactions)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    text = excluded.text, status = excluded.status, replyTo = excluded.replyTo,
                    editedAt = excluded.editedAt, isDeleted = excluded.isDeleted,
                    isUnread = excluded.isUnread, reactions = excluded.reactions
                """, arguments: [
                    message.id.uuidString, message.contact.rawValue, message.direction.rawValue, message.text,
                    message.sentAt.timeIntervalSince1970, Int64(bitPattern: message.lamport),
                    message.status.rawValue, message.replyTo?.uuidString,
                    message.editedAt?.timeIntervalSince1970, message.isDeleted, message.isUnread,
                    try Self.json(message.reactions),
                ])
            // Status, read and reaction changes leave the text alone: skip the index.
            if let previous {
                let oldText: String = previous["text"]
                let wasDeleted: Bool = previous["isDeleted"]
                if oldText == message.text && wasDeleted == message.isDeleted { return }
            }
            guard let rowid = try Int64.fetchOne(db, sql: "SELECT rowid FROM message WHERE id = ?",
                                                 arguments: [message.id.uuidString]) else { return }
            if previous != nil {
                try db.execute(sql: "DELETE FROM message_fts WHERE rowid = ?", arguments: [rowid])
            }
            if !message.isDeleted {
                try db.execute(sql: "INSERT INTO message_fts (rowid, text) VALUES (?, ?)",
                               arguments: [rowid, message.text])
            }
        }
    }

    public func unreadCounts() async throws -> [IdentityKey: Int] {
        try await queue.read { db in
            var counts: [IdentityKey: Int] = [:]
            for row in try Row.fetchAll(db, sql: """
                SELECT contact, COUNT(*) AS n FROM message WHERE isUnread = 1 AND isDeleted = 0 GROUP BY contact
                """) {
                counts[IdentityKey(rawValue: row["contact"])] = row["n"]
            }
            return counts
        }
    }

    private static func message(_ row: Row) throws -> Message {
        let replyTo: String? = row["replyTo"]
        let editedAt: Double? = row["editedAt"]
        let lamport: Int64 = row["lamport"]
        let sentAt: Double = row["sentAt"]
        let idString: String = row["id"]
        return Message(
            id: UUID(uuidString: idString) ?? UUID(),
            contact: IdentityKey(rawValue: row["contact"]),
            direction: Message.Direction(rawValue: row["direction"]) ?? .incoming,
            text: row["text"],
            sentAt: Date(timeIntervalSince1970: sentAt),
            lamport: UInt64(bitPattern: lamport),
            status: Message.Status(rawValue: row["status"]) ?? .pending,
            replyTo: replyTo.flatMap(UUID.init(uuidString:)),
            editedAt: editedAt.map(Date.init(timeIntervalSince1970:)),
            isDeleted: row["isDeleted"],
            isUnread: row["isUnread"],
            reactions: try decode([Reaction].self, row["reactions"])
        )
    }

    // MARK: Outbox

    public func enqueue(_ item: OutboxItem) async throws {
        try await queue.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO outbox (id, contact, payload, createdAt) VALUES (?, ?, ?, ?)",
                           arguments: [item.id.uuidString, item.contact.rawValue, item.payload,
                                       item.createdAt.timeIntervalSince1970])
        }
    }

    public func outbox(for contact: IdentityKey) async throws -> [OutboxItem] {
        try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM outbox WHERE contact = ? ORDER BY createdAt",
                             arguments: [contact.rawValue]).map { row in
                let id: String = row["id"]
                let createdAt: Double = row["createdAt"]
                return OutboxItem(id: UUID(uuidString: id) ?? UUID(), contact: IdentityKey(rawValue: row["contact"]),
                                  payload: row["payload"], createdAt: Date(timeIntervalSince1970: createdAt))
            }
        }
    }

    public func removeOutbox(ids: [UUID]) async throws {
        guard !ids.isEmpty else { return }
        try await queue.write { db in
            for id in ids {
                try db.execute(sql: "DELETE FROM outbox WHERE id = ?", arguments: [id.uuidString])
            }
        }
    }

    // MARK: Search

    public func search(_ query: String) async throws -> [Message] {
        let words = SearchQuery.words(query)
        guard !words.isEmpty else { return [] }
        // Each word quoted (no FTS syntax injection) and prefix-matched.
        let match = words.map { "\"\($0)\"*" }.joined(separator: " ")
        return try await queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT message.* FROM message_fts
                JOIN message ON message.rowid = message_fts.rowid
                WHERE message_fts MATCH ? AND message.isDeleted = 0
                ORDER BY message.sentAt DESC
                LIMIT 200
                """, arguments: [match]).map(Self.message)
        }
    }
}

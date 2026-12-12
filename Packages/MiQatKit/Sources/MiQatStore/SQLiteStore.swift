import Foundation
import GRDB
import MiQatCore

/// SQLite persistence through GRDB, with an FTS5 index for search.
public final class SQLiteStore: MessageStore, Sendable {
    private let queue: any DatabaseWriter

    /// Opens (or creates) the database file at `path`. A pool in WAL mode, so the UI reads
    /// while the engine writes instead of waiting in line behind it.
    public convenience init(path: String) throws {
        try self.init(queue: DatabasePool(path: path))
    }

    /// A throwaway in-memory database, for tests and previews.
    public static func inMemory() throws -> SQLiteStore {
        try SQLiteStore(queue: DatabaseQueue())
    }

    init(queue: any DatabaseWriter) throws {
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
        migrator.registerMigration("v4-groups") { db in
            try db.execute(sql: """
                ALTER TABLE message ADD COLUMN groupId TEXT;
                CREATE INDEX message_group ON message(groupId, lamport) WHERE groupId IS NOT NULL;
                CREATE INDEX message_group_unread ON message(groupId) WHERE isUnread = 1 AND groupId IS NOT NULL;
                ALTER TABLE contact ADD COLUMN isGroupOnly BOOLEAN NOT NULL DEFAULT 0;
                ALTER TABLE outbox ADD COLUMN messageId TEXT;
                CREATE INDEX outbox_message ON outbox(messageId) WHERE messageId IS NOT NULL;
                CREATE TABLE groupChain (
                    id TEXT PRIMARY KEY NOT NULL,
                    chain BLOB NOT NULL
                );
                """)
        }
        migrator.registerMigration("v5-device-sync") { db in
            // Every local change bumps its row to the end, so a sibling Mac can ask for "everything after N".
            try db.execute(sql: """
                CREATE TABLE changeLog (
                    seq INTEGER PRIMARY KEY AUTOINCREMENT,
                    kind TEXT NOT NULL,
                    key TEXT NOT NULL,
                    UNIQUE(kind, key)
                );
                CREATE TABLE syncCursor (
                    device BLOB PRIMARY KEY NOT NULL,
                    seq INTEGER NOT NULL
                );
                INSERT INTO changeLog (kind, key) SELECT 'c', hex(id) FROM contact;
                INSERT INTO changeLog (kind, key) SELECT 'g', id FROM groupChain;
                INSERT INTO changeLog (kind, key) SELECT 'm', id FROM message ORDER BY lamport;
                """)
        }
        migrator.registerMigration("v6-attachments") { db in
            try db.execute(sql: """
                ALTER TABLE message ADD COLUMN attachment TEXT;
                ALTER TABLE message ADD COLUMN linkPreview TEXT;
                ALTER TABLE message ADD COLUMN attachmentPending BOOLEAN NOT NULL DEFAULT 0;
                CREATE INDEX message_attachment_pending ON message(contact) WHERE attachmentPending = 1;
                """)
        }
        migrator.registerMigration("v7-postino") { db in
            try db.execute(sql: """
                CREATE TABLE relay (
                    id TEXT PRIMARY KEY NOT NULL,
                    recipient BLOB NOT NULL,
                    envelope BLOB NOT NULL,
                    expires DOUBLE NOT NULL
                );
                CREATE INDEX relay_recipient ON relay(recipient);
                """)
        }
        migrator.registerMigration("v8-prekeys") { db in
            try db.execute(sql: """
                ALTER TABLE contact ADD COLUMN prekeys TEXT NOT NULL DEFAULT '[]';
                CREATE TABLE prekey (
                    publicKey BLOB PRIMARY KEY NOT NULL,
                    privateKey BLOB NOT NULL,
                    created DOUBLE NOT NULL
                );
                """)
        }
        migrator.registerMigration("v9-introductions") { db in
            try db.execute(sql: """
                ALTER TABLE contact ADD COLUMN introduction TEXT;
                CREATE INDEX message_attachment_id ON message(json_extract(attachment, '$.id'))
                    WHERE attachment IS NOT NULL;
                """)
        }
        migrator.registerMigration("v10-message-order") { db in
            try db.execute(sql: """
                DROP INDEX message_contact;
                DROP INDEX message_group;
                CREATE INDEX message_contact ON message(contact, lamport, sentAt, id) WHERE groupId IS NULL;
                CREATE INDEX message_group ON message(groupId, lamport, sentAt, id) WHERE groupId IS NOT NULL;
                CREATE INDEX message_lamport ON message(lamport);
                """)
        }
        migrator.registerMigration("v11-sync-source") { db in
            try db.execute(sql: "ALTER TABLE changeLog ADD COLUMN sourceDevice BLOB")
        }
        return migrator
    }

    private static func log(_ kind: StoreChange.Kind, _ key: String, in db: Database,
                            sourceDevice: Data? = nil) throws {
        try db.execute(sql: "DELETE FROM changeLog WHERE kind = ? AND key = ?", arguments: [kind.rawValue, key])
        try db.execute(sql: "INSERT INTO changeLog (kind, key, sourceDevice) VALUES (?, ?, ?)",
                       arguments: [kind.rawValue, key, sourceDevice])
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
                INSERT OR REPLACE INTO contact
                    (id, displayName, endpoints, deviceKeys, isVerified, addressSequence, isGroupOnly, prekeys,
                     introduction)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [merged.id.rawValue, merged.displayName, try Self.json(merged.endpoints),
                                 try Self.json(merged.deviceKeys), merged.isVerified,
                                 Int64(bitPattern: merged.addressSequence), merged.isGroupOnly,
                                 try Self.json(merged.prekeys), try merged.introduction.map { try Self.json($0) }])
            try Self.log(.contact, StoreChange.key(merged.id), in: db)
        }
    }

    private static func contact(_ row: Row) throws -> Contact {
        let sequence: Int64 = row["addressSequence"]
        let introduction: String? = row["introduction"]
        return Contact(
            id: IdentityKey(rawValue: row["id"]),
            displayName: row["displayName"],
            endpoints: try decode([Endpoint].self, row["endpoints"]),
            deviceKeys: try decode([Data].self, row["deviceKeys"]),
            isVerified: row["isVerified"],
            addressSequence: UInt64(bitPattern: sequence),
            isGroupOnly: row["isGroupOnly"],
            prekeys: try decode([SignedPrekey].self, row["prekeys"]),
            introduction: try introduction.map { try decode(Introduction.self, $0) }
        )
    }

    // MARK: Messages

    public func maxLamport() async throws -> UInt64 {
        try await queue.read { db in
            UInt64(bitPattern: try Int64.fetchOne(db, sql: "SELECT MAX(lamport) FROM message") ?? 0)
        }
    }

    public func messages(with contact: IdentityKey) async throws -> [Message] {
        try await queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM message WHERE contact = ? AND groupId IS NULL ORDER BY lamport, sentAt, id
                """, arguments: [contact.rawValue]).map(Self.message)
        }
    }

    public func messages(with contact: IdentityKey, limit: Int, before: Message?) async throws -> [Message] {
        try await page(where: "contact = ? AND groupId IS NULL", contact.rawValue, limit: limit, before: before)
    }

    public func messages(inGroup group: UUID, limit: Int, before: Message?) async throws -> [Message] {
        try await page(where: "groupId = ?", group.uuidString, limit: limit, before: before)
    }

    private func page(where filter: String, _ key: any DatabaseValueConvertible & Sendable, limit: Int,
                      before: Message?) async throws -> [Message] {
        try await queue.read { db in
            var predicate = filter
            var arguments: StatementArguments = [key]
            if let before {
                predicate += " AND (lamport, sentAt, id) < (?, ?, ?)"
                arguments += [Int64(bitPattern: before.lamport), before.sentAt.timeIntervalSince1970,
                              before.id.uuidString]
            }
            arguments += [limit]
            let rows = try Row.fetchAll(db, sql: """
                SELECT * FROM message WHERE \(predicate) ORDER BY lamport DESC, sentAt DESC, id DESC LIMIT ?
                """, arguments: arguments)
            return try rows.reversed().map(Self.message)
        }
    }

    public func pendingMessages(to contact: IdentityKey) async throws -> [Message] {
        try await queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM message
                WHERE contact = ? AND groupId IS NULL AND direction = 'outgoing'
                    AND status IN ('pending', 'viaRelay') AND isDeleted = 0
                ORDER BY lamport, sentAt, id
                """, arguments: [contact.rawValue]).map(Self.message)
        }
    }

    public func markAllRead(with contact: IdentityKey) async throws -> [UUID] {
        try await markRead(where: "contact = ? AND groupId IS NULL", contact.rawValue)
    }

    public func markAllRead(inGroup group: UUID) async throws -> [UUID] {
        try await markRead(where: "groupId = ?", group.uuidString)
    }

    private func markRead(where filter: String, _ key: any DatabaseValueConvertible & Sendable) async throws -> [UUID] {
        try await queue.write { db in
            let ids = try String.fetchAll(db, sql: "SELECT id FROM message WHERE \(filter) AND isUnread = 1",
                                          arguments: [key])
            try db.execute(sql: "UPDATE message SET isUnread = 0 WHERE \(filter) AND isUnread = 1", arguments: [key])
            for id in ids { try Self.log(.message, id, in: db) }
            return ids.compactMap(UUID.init(uuidString:))
        }
    }

    public func message(withAttachment id: UUID) async throws -> Message? {
        try await queue.read { db in
            try Row.fetchOne(db, sql: """
                SELECT * FROM message WHERE attachment IS NOT NULL AND json_extract(attachment, '$.id') = ?
                """, arguments: [id.uuidString]).map(Self.message)
        }
    }

    public func message(id: UUID) async throws -> Message? {
        try await queue.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM message WHERE id = ?", arguments: [id.uuidString])
                .map(Self.message)
        }
    }

    public func save(_ message: Message) async throws {
        try await save(message, sourceDevice: nil)
    }

    public func save(_ message: Message, syncedFrom device: Data) async throws {
        try await save(message, sourceDevice: device)
    }

    /// A download belongs to this Mac. Don't move the message in the change log
    /// or overwrite an edit that arrived while writing a chunk.
    public func updateProgress(_ attachment: Attachment, for messageID: UUID) async throws {
        try await queue.write { db in
            try db.execute(sql: """
                UPDATE message SET attachment = ?, attachmentPending = ?
                WHERE id = ? AND isDeleted = 0 AND json_extract(attachment, '$.id') = ?
                """, arguments: [try Self.json(attachment), !attachment.isComplete,
                                 messageID.uuidString, attachment.id.uuidString])
        }
    }

    private func save(_ message: Message, sourceDevice: Data?) async throws {
        try await queue.write { db in
            let previous = try Row.fetchOne(db, sql: "SELECT text, isDeleted FROM message WHERE id = ?",
                                            arguments: [message.id.uuidString])
            // An upsert keeps the rowid, which the FTS row shares.
            try db.execute(sql: """
                INSERT INTO message
                    (id, contact, direction, text, sentAt, lamport, status, replyTo, editedAt,
                     isDeleted, isUnread, reactions, groupId, attachment, linkPreview, attachmentPending)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    text = excluded.text, status = excluded.status, replyTo = excluded.replyTo,
                    editedAt = excluded.editedAt, isDeleted = excluded.isDeleted,
                    isUnread = excluded.isUnread, reactions = excluded.reactions,
                    attachment = excluded.attachment, linkPreview = excluded.linkPreview,
                    attachmentPending = excluded.attachmentPending
                """, arguments: [
                    message.id.uuidString, message.contact.rawValue, message.direction.rawValue, message.text,
                    message.sentAt.timeIntervalSince1970, Int64(bitPattern: message.lamport),
                    message.status.rawValue, message.replyTo?.uuidString,
                    message.editedAt?.timeIntervalSince1970, message.isDeleted, message.isUnread,
                    try Self.json(message.reactions), message.group?.uuidString,
                    try message.attachment.map { try Self.json($0) }, try message.linkPreview.map { try Self.json($0) },
                    message.attachment.map { !$0.isComplete } ?? false,
                ])
            try Self.log(.message, message.id.uuidString, in: db, sourceDevice: sourceDevice)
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
                SELECT contact, COUNT(*) AS n FROM message
                WHERE isUnread = 1 AND isDeleted = 0 AND groupId IS NULL GROUP BY contact
                """) {
                counts[IdentityKey(rawValue: row["contact"])] = row["n"]
            }
            return counts
        }
    }

    public func groupUnreadCounts() async throws -> [UUID: Int] {
        try await queue.read { db in
            var counts: [UUID: Int] = [:]
            for row in try Row.fetchAll(db, sql: """
                SELECT groupId, COUNT(*) AS n FROM message
                WHERE isUnread = 1 AND isDeleted = 0 AND groupId IS NOT NULL GROUP BY groupId
                """) {
                let group: String = row["groupId"]
                if let id = UUID(uuidString: group) { counts[id] = row["n"] }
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
        let group: String? = row["groupId"]
        let attachmentJSON: String? = row["attachment"]
        let previewJSON: String? = row["linkPreview"]
        return Message(
            id: UUID(uuidString: idString) ?? UUID(),
            contact: IdentityKey(rawValue: row["contact"]),
            group: group.flatMap(UUID.init(uuidString:)),
            direction: Message.Direction(rawValue: row["direction"]) ?? .incoming,
            text: row["text"],
            sentAt: Date(timeIntervalSince1970: sentAt),
            lamport: UInt64(bitPattern: lamport),
            status: Message.Status(rawValue: row["status"]) ?? .pending,
            replyTo: replyTo.flatMap(UUID.init(uuidString:)),
            editedAt: editedAt.map(Date.init(timeIntervalSince1970:)),
            isDeleted: row["isDeleted"],
            isUnread: row["isUnread"],
            reactions: try decode([Reaction].self, row["reactions"]),
            attachment: try attachmentJSON.map { try decode(Attachment.self, $0) },
            linkPreview: try previewJSON.map { try decode(LinkPreview.self, $0) }
        )
    }

    // MARK: Outbox

    public func enqueue(_ item: OutboxItem) async throws {
        try await queue.write { db in
            try db.execute(sql: """
                INSERT OR REPLACE INTO outbox (id, contact, payload, createdAt, messageId) VALUES (?, ?, ?, ?, ?)
                """, arguments: [item.id.uuidString, item.contact.rawValue, item.payload,
                                 item.createdAt.timeIntervalSince1970, item.message?.uuidString])
        }
    }

    public func outbox(for contact: IdentityKey) async throws -> [OutboxItem] {
        try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM outbox WHERE contact = ? ORDER BY createdAt",
                             arguments: [contact.rawValue]).map { row in
                let id: String = row["id"]
                let createdAt: Double = row["createdAt"]
                let message: String? = row["messageId"]
                return OutboxItem(id: UUID(uuidString: id) ?? UUID(), contact: IdentityKey(rawValue: row["contact"]),
                                  payload: row["payload"], createdAt: Date(timeIntervalSince1970: createdAt),
                                  message: message.flatMap(UUID.init(uuidString:)))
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

    public func outboxCount(forMessage message: UUID) async throws -> Int {
        try await queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM outbox WHERE messageId = ?",
                             arguments: [message.uuidString]) ?? 0
        }
    }

    // MARK: Groups

    public func groupChains() async throws -> [UUID: Data] {
        try await queue.read { db in
            var result: [UUID: Data] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT id, chain FROM groupChain") {
                let id: String = row["id"]
                if let uuid = UUID(uuidString: id) { result[uuid] = row["chain"] }
            }
            return result
        }
    }

    public func saveGroupChain(_ chain: Data, for group: UUID) async throws {
        try await queue.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO groupChain (id, chain) VALUES (?, ?)",
                           arguments: [group.uuidString, chain])
            try Self.log(.group, group.uuidString, in: db)
        }
    }

    public func pendingAttachments() async throws -> [Message] {
        try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM message WHERE attachmentPending = 1 AND isDeleted = 0")
                .map(Self.message)
        }
    }

    // MARK: Prekeys

    public func myPrekeys() async throws -> [(publicKey: Data, privateKey: Data, created: Date)] {
        try await queue.read { db -> [(publicKey: Data, privateKey: Data, created: Date)] in
            try Row.fetchAll(db, sql: "SELECT * FROM prekey ORDER BY created DESC").map { row in
                let created: Double = row["created"]
                let publicKey: Data = row["publicKey"]
                let privateKey: Data = row["privateKey"]
                return (publicKey: publicKey, privateKey: privateKey, created: Date(timeIntervalSince1970: created))
            }
        }
    }

    public func saveMyPrekey(publicKey: Data, privateKey: Data, created: Date) async throws {
        try await queue.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO prekey (publicKey, privateKey, created) VALUES (?, ?, ?)",
                           arguments: [publicKey, privateKey, created.timeIntervalSince1970])
        }
    }

    public func deleteMyPrekeys(olderThan date: Date) async throws {
        try await queue.write { db in
            try db.execute(sql: "DELETE FROM prekey WHERE created < ?", arguments: [date.timeIntervalSince1970])
        }
    }

    // MARK: Postino

    public func holdRelay(_ envelope: Data, id: UUID, recipient: IdentityKey, expires: Date) async throws {
        try await queue.write { db in
            try db.execute(sql: "INSERT OR IGNORE INTO relay (id, recipient, envelope, expires) VALUES (?, ?, ?, ?)",
                           arguments: [id.uuidString, recipient.rawValue, envelope, expires.timeIntervalSince1970])
        }
    }

    public func heldRelays(for recipient: IdentityKey, now: Date) async throws -> [Data] {
        try await queue.write { db in
            try db.execute(sql: "DELETE FROM relay WHERE expires <= ?", arguments: [now.timeIntervalSince1970])
            return try Data.fetchAll(db, sql: "SELECT envelope FROM relay WHERE recipient = ?",
                                     arguments: [recipient.rawValue])
        }
    }

    public func removeRelays(ids: [UUID]) async throws {
        guard !ids.isEmpty else { return }
        try await queue.write { db in
            for id in ids { try db.execute(sql: "DELETE FROM relay WHERE id = ?", arguments: [id.uuidString]) }
        }
    }

    public func relayUsage() async throws -> Int {
        try await queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COALESCE(SUM(LENGTH(envelope)), 0) FROM relay") ?? 0
        }
    }

    // MARK: Device sync

    public func changes(after seq: UInt64, limit: Int) async throws -> [StoreChange] {
        try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM changeLog WHERE seq > ? ORDER BY seq LIMIT ?",
                             arguments: [Int64(bitPattern: seq), limit]).compactMap { row in
                let seq: Int64 = row["seq"]
                let kind: String = row["kind"]
                return StoreChange.Kind(rawValue: kind).map {
                    StoreChange(seq: UInt64(bitPattern: seq), kind: $0, key: row["key"],
                                sourceDevice: row["sourceDevice"])
                }
            }
        }
    }

    public func syncCursor(for device: Data) async throws -> UInt64 {
        try await queue.read { db in
            UInt64(bitPattern: try Int64.fetchOne(db, sql: "SELECT seq FROM syncCursor WHERE device = ?",
                                                  arguments: [device]) ?? 0)
        }
    }

    public func setSyncCursor(_ seq: UInt64, for device: Data) async throws {
        try await queue.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO syncCursor (device, seq) VALUES (?, ?)",
                           arguments: [device, Int64(bitPattern: seq)])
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

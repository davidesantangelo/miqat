import Foundation
import MiQatCore

/// Local persistence: contacts, messages, the control-frame outbox and full-text search.
public protocol MessageStore: Sendable {
    func contacts() async throws -> [Contact]
    func save(_ contact: Contact) async throws

    /// Largest Lamport timestamp in any chat, or zero before the first message.
    func maxLamport() async throws -> UInt64
    func messages(with contact: IdentityKey) async throws -> [Message]
    /// The newest `limit` messages older than `before` (or the newest overall), oldest first.
    /// A negative limit returns all matches.
    func messages(with contact: IdentityKey, limit: Int, before: Message?) async throws -> [Message]
    /// Outgoing messages not yet acknowledged, oldest first.
    func pendingMessages(to contact: IdentityKey) async throws -> [Message]
    /// Clears the unread flag of a chat and returns the ids that were unread.
    func markAllRead(with contact: IdentityKey) async throws -> [UUID]

    func messages(inGroup group: UUID, limit: Int, before: Message?) async throws -> [Message]
    func markAllRead(inGroup group: UUID) async throws -> [UUID]
    func groupUnreadCounts() async throws -> [UUID: Int]
    /// Each group's operation chain, encoded by the engine.
    func groupChains() async throws -> [UUID: Data]
    func saveGroupChain(_ chain: Data, for group: UUID) async throws
    /// Outbox items still delivering a group message.
    func outboxCount(forMessage message: UUID) async throws -> Int

    /// Envelopes I hold for offline contacts of my contacts, as a postino.
    func holdRelay(_ envelope: Data, id: UUID, recipient: IdentityKey, expires: Date) async throws
    /// Held envelopes for someone, after dropping the expired ones.
    func heldRelays(for recipient: IdentityKey, now: Date) async throws -> [Data]
    func removeRelays(ids: [UUID]) async throws
    /// Bytes held for others.
    func relayUsage() async throws -> Int

    /// Messages whose file is not complete on this Mac yet.
    func pendingAttachments() async throws -> [Message]

    /// My own prekeys' private halves, newest first.
    func myPrekeys() async throws -> [(publicKey: Data, privateKey: Data, created: Date)]
    func saveMyPrekey(publicKey: Data, privateKey: Data, created: Date) async throws
    func deleteMyPrekeys(olderThan date: Date) async throws

    /// Local changes in order, for syncing with my other Macs.
    func changes(after seq: UInt64, limit: Int) async throws -> [StoreChange]
    func syncCursor(for device: Data) async throws -> UInt64
    func setSyncCursor(_ seq: UInt64, for device: Data) async throws
    func message(id: UUID) async throws -> Message?
    /// The message that carries this attachment.
    func message(withAttachment id: UUID) async throws -> Message?
    func save(_ message: Message) async throws
    func save(_ message: Message, syncedFrom device: Data) async throws
    func updateProgress(_ attachment: Attachment, for messageID: UUID) async throws
    func unreadCounts() async throws -> [IdentityKey: Int]

    func enqueue(_ item: OutboxItem) async throws
    func outbox(for contact: IdentityKey) async throws -> [OutboxItem]
    func removeOutbox(ids: [UUID]) async throws

    /// Messages whose text matches every word of the query (prefix match), newest first.
    func search(_ query: String) async throws -> [Message]
}

public extension MessageStore {
    // Stores without origin tracking may harmlessly echo an update.
    func save(_ message: Message, syncedFrom device: Data) async throws {
        try await save(message)
    }

    func updateProgress(_ attachment: Attachment, for messageID: UUID) async throws {
        guard var message = try await message(id: messageID), message.attachment?.id == attachment.id,
              !message.isDeleted else { return }
        message.attachment = attachment
        try await save(message)
    }
}

/// One entry of the change log: something that was saved, newest last.
public struct StoreChange: Sendable, Hashable {
    public enum Kind: String, Sendable { case message = "m", contact = "c", group = "g" }
    public let seq: UInt64
    public let kind: Kind
    /// Message or group UUID string, or the contact's identity key in hex.
    public let key: String
    /// Only the device that supplied this exact version may skip it.
    public let sourceDevice: Data?

    public init(seq: UInt64, kind: Kind, key: String, sourceDevice: Data? = nil) {
        self.seq = seq
        self.kind = kind
        self.key = key
        self.sourceDevice = sourceDevice
    }

    public static func key(_ id: IdentityKey) -> String {
        id.rawValue.map { String(format: "%02X", $0) }.joined()
    }

    public static func identity(fromKey key: String) -> IdentityKey? {
        var bytes: [UInt8] = []
        var index = key.startIndex
        while index < key.endIndex {
            let next = key.index(index, offsetBy: 2, limitedBy: key.endIndex) ?? key.endIndex
            guard let byte = UInt8(key[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return bytes.count == 32 ? IdentityKey(rawValue: Data(bytes)) : nil
    }
}

extension Contact {
    /// Merges what a newer record knows into this contact.
    public func merged(with newer: Contact) -> Contact {
        var merged = self
        merged.displayName = newer.displayName.isEmpty ? displayName : newer.displayName
        merged.endpoints = newer.endpoints.isEmpty ? endpoints : newer.endpoints
        for key in newer.deviceKeys where !merged.deviceKeys.contains(key) {
            merged.deviceKeys.append(key)
        }
        merged.isVerified = isVerified || newer.isVerified
        merged.addressSequence = Swift.max(addressSequence, newer.addressSequence)
        // Once there is a direct chat, the contact stays visible.
        merged.isGroupOnly = isGroupOnly && newer.isGroupOnly
        merged.introduction = newer.introduction ?? introduction
        // One prekey per device: the newest.
        for prekey in newer.prekeys {
            if let i = merged.prekeys.firstIndex(where: { $0.deviceKey == prekey.deviceKey }) {
                if prekey.created > merged.prekeys[i].created { merged.prekeys[i] = prekey }
            } else {
                merged.prekeys.append(prekey)
            }
        }
        return merged
    }
}

enum SearchQuery {
    /// Lowercased words of the query.
    static func words(_ query: String) -> [String] {
        query.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
}

private extension Message {
    var historyKey: (UInt64, Date, String) { (lamport, sentAt, id.uuidString) }
}

/// In-memory store for previews and tests.
public actor InMemoryStore: MessageStore {
    private var storedContacts: [Contact] = []
    private var storedMessages: [UUID: Message] = [:]
    private var storedOutbox: [OutboxItem] = []
    private var storedChains: [UUID: Data] = [:]
    private var changeLog: [StoreChange] = []
    private var nextSeq: UInt64 = 1
    private var cursors: [Data: UInt64] = [:]

    private func log(_ kind: StoreChange.Kind, _ key: String, sourceDevice: Data? = nil) {
        changeLog.removeAll { $0.kind == kind && $0.key == key }
        changeLog.append(StoreChange(seq: nextSeq, kind: kind, key: key, sourceDevice: sourceDevice))
        nextSeq += 1
    }

    public func changes(after seq: UInt64, limit: Int) -> [StoreChange] {
        Array(changeLog.filter { $0.seq > seq }.prefix(limit))
    }

    public func syncCursor(for device: Data) -> UInt64 { cursors[device] ?? 0 }

    private var relays: [UUID: (recipient: IdentityKey, envelope: Data, expires: Date)] = [:]

    public func holdRelay(_ envelope: Data, id: UUID, recipient: IdentityKey, expires: Date) {
        if relays[id] == nil { relays[id] = (recipient, envelope, expires) }
    }

    public func heldRelays(for recipient: IdentityKey, now: Date) -> [Data] {
        relays = relays.filter { $0.value.expires > now }
        return relays.values.filter { $0.recipient == recipient }.map(\.envelope)
    }

    public func removeRelays(ids: [UUID]) { for id in ids { relays[id] = nil } }

    public func relayUsage() -> Int { relays.values.reduce(0) { $0 + $1.envelope.count } }

    private var prekeyStore: [(publicKey: Data, privateKey: Data, created: Date)] = []

    public func myPrekeys() -> [(publicKey: Data, privateKey: Data, created: Date)] {
        prekeyStore.sorted { $0.created > $1.created }
    }

    public func saveMyPrekey(publicKey: Data, privateKey: Data, created: Date) {
        prekeyStore.append((publicKey, privateKey, created))
    }

    public func deleteMyPrekeys(olderThan date: Date) { prekeyStore.removeAll { $0.created < date } }

    public func pendingAttachments() -> [Message] {
        storedMessages.values.filter { !$0.isDeleted && $0.attachment.map { !$0.isComplete } ?? false }
    }

    public func setSyncCursor(_ seq: UInt64, for device: Data) { cursors[device] = seq }

    public init(contacts: [Contact] = []) { self.storedContacts = contacts }

    public func contacts() -> [Contact] { storedContacts }

    /// Inserts a new contact, or merges device keys and endpoints into an existing one.
    public func save(_ contact: Contact) {
        if let i = storedContacts.firstIndex(where: { $0.id == contact.id }) {
            storedContacts[i] = storedContacts[i].merged(with: contact)
        } else {
            storedContacts.append(contact)
        }
        log(.contact, StoreChange.key(contact.id))
    }

    public func maxLamport() -> UInt64 {
        storedMessages.values.lazy.map(\.lamport).max() ?? 0
    }

    public func messages(with contact: IdentityKey) -> [Message] {
        messages(with: contact, limit: .max, before: nil)
    }

    public func messages(with contact: IdentityKey, limit: Int, before: Message?) -> [Message] {
        page(storedMessages.values.filter { $0.contact == contact && $0.group == nil },
             limit: limit, before: before)
    }

    public func pendingMessages(to contact: IdentityKey) -> [Message] {
        messages(with: contact).filter {
            $0.direction == .outgoing && ($0.status == .pending || $0.status == .viaRelay) && !$0.isDeleted
        }
    }

    public func markAllRead(with contact: IdentityKey) -> [UUID] {
        let ids = storedMessages.values.filter { $0.contact == contact && $0.group == nil && $0.isUnread }.map(\.id)
        for id in ids {
            storedMessages[id]?.isUnread = false
            log(.message, id.uuidString)
        }
        return ids
    }

    public func messages(inGroup group: UUID, limit: Int, before: Message?) -> [Message] {
        page(storedMessages.values.filter { $0.group == group }, limit: limit, before: before)
    }

    private func page(_ messages: [Message], limit: Int, before: Message?) -> [Message] {
        var candidates = messages
        if let before {
            let cursor = before.historyKey
            candidates.removeAll { $0.historyKey >= cursor }
        }
        candidates.sort { $0.historyKey < $1.historyKey }
        return limit < 0 ? candidates : Array(candidates.suffix(limit))
    }

    public func markAllRead(inGroup group: UUID) -> [UUID] {
        let ids = storedMessages.values.filter { $0.group == group && $0.isUnread }.map(\.id)
        for id in ids {
            storedMessages[id]?.isUnread = false
            log(.message, id.uuidString)
        }
        return ids
    }

    public func groupUnreadCounts() -> [UUID: Int] {
        var counts: [UUID: Int] = [:]
        for message in storedMessages.values where message.isUnread && !message.isDeleted {
            if let group = message.group { counts[group, default: 0] += 1 }
        }
        return counts
    }

    public func groupChains() -> [UUID: Data] { storedChains }

    public func saveGroupChain(_ chain: Data, for group: UUID) {
        storedChains[group] = chain
        log(.group, group.uuidString)
    }

    public func outboxCount(forMessage message: UUID) -> Int {
        storedOutbox.filter { $0.message == message }.count
    }

    public func message(id: UUID) -> Message? { storedMessages[id] }

    public func message(withAttachment id: UUID) -> Message? {
        storedMessages.values.first { $0.attachment?.id == id }
    }

    public func save(_ message: Message) {
        storedMessages[message.id] = message
        log(.message, message.id.uuidString)
    }

    public func save(_ message: Message, syncedFrom device: Data) async throws {
        storedMessages[message.id] = message
        log(.message, message.id.uuidString, sourceDevice: device)
    }

    public func updateProgress(_ attachment: Attachment, for messageID: UUID) async throws {
        guard storedMessages[messageID]?.attachment?.id == attachment.id,
              storedMessages[messageID]?.isDeleted == false else { return }
        storedMessages[messageID]?.attachment = attachment
    }

    public func unreadCounts() -> [IdentityKey: Int] {
        var counts: [IdentityKey: Int] = [:]
        for message in storedMessages.values where message.isUnread && !message.isDeleted && message.group == nil {
            counts[message.contact, default: 0] += 1
        }
        return counts
    }

    public func enqueue(_ item: OutboxItem) { storedOutbox.append(item) }

    public func outbox(for contact: IdentityKey) -> [OutboxItem] {
        storedOutbox.filter { $0.contact == contact }
    }

    public func removeOutbox(ids: [UUID]) {
        let set = Set(ids)
        storedOutbox.removeAll { set.contains($0.id) }
    }

    public func search(_ query: String) -> [Message] {
        let words = SearchQuery.words(query)
        guard !words.isEmpty else { return [] }
        return storedMessages.values.filter { message in
            guard !message.isDeleted else { return false }
            let textWords = SearchQuery.words(message.text)
            return words.allSatisfy { word in textWords.contains { $0.hasPrefix(word) } }
        }
        .sorted { $0.sentAt > $1.sentAt }
    }
}

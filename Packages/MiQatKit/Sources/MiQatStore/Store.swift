import Foundation
import MiQatCore

/// Local persistence: contacts, messages, the control-frame outbox and full-text search.
public protocol MessageStore: Sendable {
    func contacts() async throws -> [Contact]
    func save(_ contact: Contact) async throws

    func messages(with contact: IdentityKey) async throws -> [Message]
    /// The newest `limit` messages older than `before` (or the newest overall), oldest first.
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
    func message(id: UUID) async throws -> Message?
    func save(_ message: Message) async throws
    func unreadCounts() async throws -> [IdentityKey: Int]

    func enqueue(_ item: OutboxItem) async throws
    func outbox(for contact: IdentityKey) async throws -> [OutboxItem]
    func removeOutbox(ids: [UUID]) async throws

    /// Messages whose text matches every word of the query (prefix match), newest first.
    func search(_ query: String) async throws -> [Message]
}

extension Contact {
    /// Merges what a newer record knows into this contact.
    func merged(with newer: Contact) -> Contact {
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

/// In-memory store for previews and tests.
public actor InMemoryStore: MessageStore {
    private var storedContacts: [Contact] = []
    private var storedMessages: [UUID: Message] = [:]
    private var storedOutbox: [OutboxItem] = []
    private var storedChains: [UUID: Data] = [:]

    public init(contacts: [Contact] = []) { self.storedContacts = contacts }

    public func contacts() -> [Contact] { storedContacts }

    /// Inserts a new contact, or merges device keys and endpoints into an existing one.
    public func save(_ contact: Contact) {
        if let i = storedContacts.firstIndex(where: { $0.id == contact.id }) {
            storedContacts[i] = storedContacts[i].merged(with: contact)
        } else {
            storedContacts.append(contact)
        }
    }

    public func messages(with contact: IdentityKey) -> [Message] {
        storedMessages.values.filter { $0.contact == contact && $0.group == nil }
            .sorted { ($0.lamport, $0.sentAt) < ($1.lamport, $1.sentAt) }
    }

    public func messages(with contact: IdentityKey, limit: Int, before: Message?) -> [Message] {
        var all = messages(with: contact)
        if let before {
            all = all.filter { ($0.lamport, $0.sentAt) < (before.lamport, before.sentAt) }
        }
        return Array(all.suffix(limit))
    }

    public func pendingMessages(to contact: IdentityKey) -> [Message] {
        messages(with: contact).filter { $0.direction == .outgoing && $0.status == .pending && !$0.isDeleted }
    }

    public func markAllRead(with contact: IdentityKey) -> [UUID] {
        let ids = storedMessages.values.filter { $0.contact == contact && $0.group == nil && $0.isUnread }.map(\.id)
        for id in ids { storedMessages[id]?.isUnread = false }
        return ids
    }

    public func messages(inGroup group: UUID, limit: Int, before: Message?) -> [Message] {
        var all = storedMessages.values.filter { $0.group == group }
            .sorted { ($0.lamport, $0.sentAt) < ($1.lamport, $1.sentAt) }
        if let before {
            all = all.filter { ($0.lamport, $0.sentAt) < (before.lamport, before.sentAt) }
        }
        return Array(all.suffix(limit))
    }

    public func markAllRead(inGroup group: UUID) -> [UUID] {
        let ids = storedMessages.values.filter { $0.group == group && $0.isUnread }.map(\.id)
        for id in ids { storedMessages[id]?.isUnread = false }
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

    public func saveGroupChain(_ chain: Data, for group: UUID) { storedChains[group] = chain }

    public func outboxCount(forMessage message: UUID) -> Int {
        storedOutbox.filter { $0.message == message }.count
    }

    public func message(id: UUID) -> Message? { storedMessages[id] }

    public func save(_ message: Message) { storedMessages[message.id] = message }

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

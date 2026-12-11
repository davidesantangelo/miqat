import Foundation
import MiQatCore

/// Local persistence. The GRDB-backed implementation arrives in M3.
public protocol MessageStore: Sendable {
    func contacts() async throws -> [Contact]
    func messages(with contact: IdentityKey) async throws -> [Message]
    func save(_ message: Message) async throws
    func save(_ contact: Contact) async throws
}

/// In-memory store for previews and tests.
public actor InMemoryStore: MessageStore {
    private var storedContacts: [Contact] = []
    private var storedMessages: [Message] = []

    public init(contacts: [Contact] = []) { self.storedContacts = contacts }

    public func contacts() -> [Contact] { storedContacts }

    public func messages(with contact: IdentityKey) -> [Message] {
        storedMessages.filter { $0.contact == contact }.sorted { $0.lamport < $1.lamport }
    }

    public func save(_ message: Message) {
        storedMessages.removeAll { $0.id == message.id }
        storedMessages.append(message)
    }

    /// Inserts a new contact, or merges device keys and endpoints into an existing one.
    public func save(_ contact: Contact) {
        if let i = storedContacts.firstIndex(where: { $0.id == contact.id }) {
            var merged = storedContacts[i]
            merged.displayName = contact.displayName
            merged.endpoints = contact.endpoints.isEmpty ? merged.endpoints : contact.endpoints
            for key in contact.deviceKeys where !merged.deviceKeys.contains(key) {
                merged.deviceKeys.append(key)
            }
            merged.isVerified = merged.isVerified || contact.isVerified
            storedContacts[i] = merged
        } else {
            storedContacts.append(contact)
        }
    }
}

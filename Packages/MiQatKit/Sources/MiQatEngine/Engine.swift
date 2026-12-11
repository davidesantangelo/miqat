import Foundation
import MiQatCore
import MiQatCrypto
import MiQatNet
import MiQatStore

/// Orchestrates delivery, retries, sync and address gossip. The UI talks only to this.
public actor Engine {
    private let store: MessageStore
    private var clock = LamportClock()

    public init(store: MessageStore) {
        self.store = store
    }

    /// Queues a message for a contact. Network delivery arrives in M2.
    @discardableResult
    public func send(_ text: String, to contact: IdentityKey) async throws -> Message {
        let message = Message(contact: contact, direction: .outgoing, text: text, lamport: clock.tick())
        try await store.save(message)
        return message
    }

    public func contacts() async throws -> [Contact] { try await store.contacts() }

    /// Adds (or updates) the contact described by a verified invite.
    @discardableResult
    public func addContact(from invite: Invite) async throws -> Contact {
        let contact = invite.contact
        try await store.save(contact)
        return contact
    }

    public func messages(with contact: IdentityKey) async throws -> [Message] {
        try await store.messages(with: contact)
    }
}

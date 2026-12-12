import Foundation
import MiQatCore
import MiQatCrypto
import MiQatStore

/// Group chats: a signed membership chain that every member keeps, and messages fanned out
/// to each member over the same direct channels as one-to-one chats. Delivery to a member who
/// is offline waits in the outbox, like any other frame.
extension Engine {
    // MARK: Reading

    public func groups() -> [GroupState] {
        groupStates.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func group(_ id: UUID) -> GroupState? { groupStates[id] }

    public func messages(inGroup group: UUID, limit: Int, before: Message? = nil) async throws -> [Message] {
        try await store.messages(inGroup: group, limit: limit, before: before)
    }

    public func groupUnreadCounts() async throws -> [UUID: Int] { try await store.groupUnreadCounts() }

    /// Clears the unread flag of a group chat. Groups send no read receipts.
    public func markRead(group: UUID) async throws {
        let ids = try await store.markAllRead(inGroup: group)
        if !ids.isEmpty { emit(.groupsChanged) }
    }

    // MARK: Changing membership

    /// Creates a group with me and the given contacts, and sends it to them.
    @discardableResult
    public func createGroup(name: String, members: [IdentityKey]) async throws -> GroupState {
        guard let account else { throw EngineError.notStarted }
        let contacts = try await store.contacts()
        let cards = members.compactMap { id in contacts.first { $0.id == id }.map(GroupMember.init) }
        let state = try GroupState.create(name: name, me: me(account), members: cards, by: account.identity)
        try await persist(state)
        try await distribute(state, to: state.memberIDs)
        emit(.groupsChanged)
        return state
    }

    public func addMembers(_ ids: [IdentityKey], to group: UUID) async throws {
        let contacts = try await store.contacts()
        let cards = ids.compactMap { id in contacts.first { $0.id == id }.map(GroupMember.init) }
        guard !cards.isEmpty else { return }
        try await commit(.add(cards), in: group)
    }

    /// Removes a member (admin only), or me if `id` is my identity.
    public func removeMember(_ id: IdentityKey, from group: UUID) async throws {
        try await commit(.remove(id.rawValue), in: group)
    }

    public func renameGroup(_ group: UUID, to name: String) async throws {
        try await commit(.rename(name), in: group)
    }

    public func leaveGroup(_ group: UUID) async throws {
        try await commit(.leave, in: group)
    }

    // MARK: Sending

    /// Stores the message and queues one copy for each other member.
    @discardableResult
    public func send(_ text: String, toGroup group: UUID, replyTo: UUID? = nil,
                     attachment: Attachment? = nil) async throws -> Message {
        guard let account, let state = groupStates[group] else { throw EngineError.notStarted }
        let me = account.identity.publicKey
        guard state.isMember(me) else { throw GroupError.notAMember }
        let others = state.memberIDs.filter { $0 != me }
        try Self.checkFits(.groupMessage(op: UUID(), group: group, message: WireMessage(
            Message(contact: me, group: group, direction: .outgoing, text: text, lamport: 0, replyTo: replyTo,
                    attachment: attachment))))
        let preview = await linkPreview(for: text)
        let lamport = try await nextLamport()
        var message = Message(contact: me, group: group, direction: .outgoing, text: text, lamport: lamport,
                              status: others.isEmpty ? .delivered : .pending, replyTo: replyTo,
                              attachment: attachment, linkPreview: preview)
        if (try? Self.checkFits(.groupMessage(op: UUID(), group: group, message: WireMessage(message)))) == nil {
            message.linkPreview = nil
        }
        try await store.save(message)
        emit(.groupsChanged)
        for member in others {
            let op = UUID()
            try await enqueue(.groupMessage(op: op, group: group, message: WireMessage(message)),
                              id: op, to: member, message: message.id)
        }
        return message
    }

    // MARK: Internals

    func loadGroups() async {
        guard let chains = try? await store.groupChains() else { return }
        for (id, data) in chains {
            guard let chain = try? JSONDecoder.wire.decode([GroupOperation].self, from: data),
                  let state = try? GroupState(chain: chain) else { continue }
            groupStates[id] = state
        }
    }

    /// Who gets reactions, edits and deletes of a message: the other person, or the other group members.
    func recipients(of message: Message) -> [IdentityKey] {
        guard let group = message.group else { return [message.contact] }
        let me = account?.identity.publicKey
        return groupStates[group]?.memberIDs.filter { $0 != me } ?? []
    }

    func mayReact(_ sender: IdentityKey, to message: Message) -> Bool {
        if let group = message.group { return groupStates[group]?.isMember(sender) ?? false }
        return message.contact == sender
    }

    /// A group message turns delivered once no outbox copy is left.
    func markDeliveredIfComplete(_ ids: Set<UUID>) async {
        for id in ids {
            guard (try? await store.outboxCount(forMessage: id)) == 0,
                  var message = try? await store.message(id: id), message.status == .pending else { continue }
            message.status = .delivered
            try? await store.save(message)
        }
        if !ids.isEmpty { emit(.groupsChanged) }
    }

    func receiveGroupChain(_ chain: [GroupOperation], from sender: IdentityKey) async {
        guard let account, let incoming = try? GroupState(chain: chain) else { return }
        let me = account.identity.publicKey
        // The sender must be in the group, or have made its last change (leaving, removing).
        guard incoming.isMember(sender) || chain.last?.author == sender.rawValue else { return }
        let chosen: GroupState
        if let existing = groupStates[incoming.id] {
            // Same group only if the histories start from the same creation.
            guard existing.chain.first == incoming.chain.first else { return }
            chosen = GroupState.preferred(existing, incoming)
            guard chosen != existing else { return }
        } else {
            guard incoming.isMember(me) else { return }
            chosen = incoming
        }
        try? await persist(chosen)
        emit(.groupsChanged)
    }

    func receiveGroupMessage(_ wire: WireMessage, in group: UUID, from sender: IdentityKey) async -> Bool {
        guard let state = groupStates[group], state.isMember(sender) else { return false }
        // Malformed: acked so the sender stops retrying, but dropped.
        guard var wire = wire.checked else { return true }
        clock.observe(wire.lamport)
        if (try? await store.message(id: wire.id)) == nil {
            wire.attachment = await unusedAttachment(wire.attachment)
            let message = Message(id: wire.id, contact: sender, group: group, direction: .incoming, text: wire.text,
                                  sentAt: wire.sentAt, lamport: wire.lamport, status: .delivered,
                                  replyTo: wire.replyTo, isUnread: true,
                                  attachment: wire.attachment?.announced, linkPreview: wire.preview)
            try? await store.save(message)
            emit(.groupsChanged)
            emit(.messageReceived(message))
            await startDownload(of: message, from: sender)
        }
        return true
    }

    private func me(_ account: LocalAccount) -> GroupMember {
        GroupMember(identityKey: account.identity.publicKey.rawValue,
                    displayName: String(account.displayName.prefix(GroupMember.maxName)),
                    deviceKeys: [account.device.agreementKey.publicKey.rawRepresentation],
                    endpoints: Array(localEndpoints().prefix(2)))
    }

    private func commit(_ change: GroupOperation.Change, in group: UUID) async throws {
        guard let account, var state = groupStates[group] else { throw EngineError.notStarted }
        let before = state.memberIDs
        _ = try state.perform(change, by: account.identity)
        try await persist(state)
        // Everyone who was or is a member learns the change, so removed members know too.
        try await distribute(state, to: Array(Set(before + state.memberIDs)))
        emit(.groupsChanged)
    }

    /// Saves the chain, and every member I can't reach yet as a hidden contact.
    /// A group learned from another of my Macs.
    func adoptGroup(_ state: GroupState) async {
        try? await persist(state)
    }

    private func persist(_ state: GroupState) async throws {
        try await store.saveGroupChain(Self.encode(state.chain), for: state.id)
        let known = Set(try await store.contacts().map(\.id))
        let me = account?.identity.publicKey
        for member in state.members where member.id != me && !known.contains(member.id) {
            var contact = member.contact
            contact.isGroupOnly = true
            try await store.save(contact)
        }
        // Shown only once its members are saved as contacts.
        groupStates[state.id] = state
        emit(.contactsChanged)
    }

    private func distribute(_ state: GroupState, to members: [IdentityKey]) async throws {
        let me = account?.identity.publicKey
        for member in members where member != me {
            let op = UUID()
            try await enqueue(.groupChain(op: op, chain: state.chain), id: op, to: member)
        }
    }
}

public enum EngineError: Error, Equatable {
    case notStarted
    /// The text doesn't fit in one frame, even after the link preview is left out.
    case messageTooLong
}

extension Engine {
    static func encode(_ chain: [GroupOperation]) -> Data {
        (try? JSONEncoder.wire.encode(chain)) ?? Data()
    }
}

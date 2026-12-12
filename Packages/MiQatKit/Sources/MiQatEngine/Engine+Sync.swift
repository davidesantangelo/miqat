import Foundation
import MiQatCore
import MiQatCrypto
import MiQatNet
import MiQatStore

/// Keeping my own Macs in step. Contacts deliver to whichever of my Macs is online; that Mac
/// then shares the change with my other Macs over a direct channel between them (same identity,
/// different device key). Each Mac pulls the other's change log after a cursor it remembers,
/// so a Mac that was off for a week catches up in one go.
extension Engine {
    static let syncPageSize = 200

    /// Everything else goes through here, so my other Macs hear about every change.
    func emit(_ event: EngineEvent) {
        sink.yield(event)
        switch event {
        case .contactsChanged, .messagesChanged, .groupsChanged: scheduleSyncHint()
        case .presenceChanged, .reachabilityChanged, .messageReceived, .downloadFailed: break
        }
    }

    private func scheduleSyncHint() {
        guard let me = account?.identity.publicKey, channels[me] != nil else { return }
        syncHintTask?.cancel()
        syncHintTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let channel = channels[me] else { return }
            try? await channel.send(Self.encode(.syncHint))
        }
    }

    /// Saves other devices of my account as a hidden contact, then dials one of them.
    func rememberSiblings(_ keys: [Data], endpoints: [Endpoint]) async {
        guard let account else { return }
        let myDevice = account.device.agreementKey.publicKey.rawRepresentation
        let siblings = keys.filter { $0 != myDevice }
        guard !siblings.isEmpty else { return }
        let me = account.identity.publicKey
        let existing = try? await store.contacts().first { $0.id == me }
        let newKeys = siblings.filter { !(existing?.deviceKeys.contains($0) ?? false) }
        let newEndpoints = endpoints.filter { !(existing?.endpoints.contains($0) ?? false) }
        if existing == nil || !newKeys.isEmpty || !newEndpoints.isEmpty {
            var contact = existing ?? Contact(id: me, displayName: account.displayName, isGroupOnly: true)
            contact.deviceKeys += newKeys
            contact.endpoints = Array((contact.endpoints + newEndpoints).prefix(8))
            try? await store.save(contact)
        }
        if channels[me] == nil { Task { await self.connect(to: me) } }
    }

    /// Tells a contact which of its Macs I know, so they can find each other.
    func tellDevices(over channel: SecureChannel, about id: IdentityKey) async {
        guard let contact = try? await store.contacts().first(where: { $0.id == id }),
              contact.deviceKeys.count > 1 else { return }
        try? await channel.send(Self.encode(.devices(keys: contact.deviceKeys, endpoints: contact.endpoints)))
    }

    func requestSync(over channel: SecureChannel) async {
        let cursor = (try? await store.syncCursor(for: channel.remoteDeviceKey)) ?? 0
        try? await channel.send(Self.encode(.syncRequest(after: cursor)))
    }

    func answerSync(after cursor: UInt64, over channel: SecureChannel) async {
        guard let changes = try? await store.changes(after: cursor, limit: Self.syncPageSize) else { return }
        var items: [SyncItem] = []
        let chains = changes.contains { $0.kind == .group } ? ((try? await store.groupChains()) ?? [:]) : [:]
        let contacts = changes.contains { $0.kind == .contact } ? ((try? await store.contacts()) ?? []) : []
        let me = account?.identity.publicKey
        // A batch must fit in one frame: it stops early once the items reach the budget, and the
        // sibling asks for the rest. An item too large for any frame is skipped rather than stall sync.
        let budget = Self.maxFramePayload - 1024
        var size = 0
        var upTo = cursor
        var truncated = false
        for change in changes {
            if change.sourceDevice == channel.remoteDeviceKey {
                upTo = change.seq
                continue
            }
            var item: SyncItem?
            switch change.kind {
            case .message:
                if let id = UUID(uuidString: change.key), let message = try? await store.message(id: id) {
                    item = .message(message)
                }
            case .contact:
                if let id = StoreChange.identity(fromKey: change.key), id != me,
                   let contact = contacts.first(where: { $0.id == id }) {
                    item = .contact(contact)
                }
            case .group:
                if let id = UUID(uuidString: change.key), let data = chains[id],
                   let chain = try? JSONDecoder.wire.decode([GroupOperation].self, from: data) {
                    item = .group(chain)
                }
            }
            if let item {
                let itemSize = ((try? JSONEncoder.wire.encode(item))?.count ?? 0) + 1
                if itemSize <= budget {
                    if size + itemSize > budget {
                        truncated = true
                        break
                    }
                    items.append(item)
                    size += itemSize
                }
            }
            upTo = change.seq
        }
        try? await channel.sendFrame(.syncBatch(items: items, upTo: upTo,
                                               more: truncated || changes.count == Self.syncPageSize))
    }

    /// Applies a sibling's changes. Only real changes are saved, so the two Macs stop echoing.
    func applySync(_ items: [SyncItem], upTo: UInt64, more: Bool, from channel: SecureChannel) async {
        var contactsChanged = false, groupsChanged = false
        var needsReply = false
        var chats: Set<IdentityKey> = []
        for item in items {
            switch item {
            case .message(var incoming):
                clock.observe(incoming.lamport)
                // The file itself is not synced: this Mac fetches its own copy.
                incoming.attachment = incoming.attachment?.announced
                let existing = try? await store.message(id: incoming.id)
                let merged = existing.map { $0.merged(with: incoming) } ?? incoming
                guard merged != existing else { continue }
                var shared = merged
                shared.attachment = shared.attachment?.announced
                do {
                    if shared == incoming {
                        try await store.save(merged, syncedFrom: channel.remoteDeviceKey)
                    } else {
                        // A merge that retained local edits still has to reach the sender.
                        try await store.save(merged)
                        needsReply = true
                    }
                } catch {
                    // Leave the cursor behind so the next pull can retry this message.
                    return
                }
                if merged.group != nil { groupsChanged = true } else { chats.insert(merged.contact) }
            case .contact(let incoming):
                guard incoming.id != account?.identity.publicKey else { continue }
                let existing = try? await store.contacts().first { $0.id == incoming.id }
                let merged = existing.map { $0.merged(with: incoming) } ?? incoming
                guard merged != existing else { continue }
                try? await store.save(merged)
                contactsChanged = true
            case .group(let chain):
                guard let state = try? GroupState(chain: chain) else { continue }
                if let existing = groupStates[state.id] {
                    guard existing.chain.first == state.chain.first else { continue }
                    let chosen = GroupState.preferred(existing, state)
                    guard chosen != existing else { continue }
                    await adoptGroup(chosen)
                } else {
                    await adoptGroup(state)
                }
                groupsChanged = true
            }
        }
        try? await store.setSyncCursor(upTo, for: channel.remoteDeviceKey)
        if contactsChanged { emit(.contactsChanged) }
        if groupsChanged { sink.yield(.groupsChanged) }
        for chat in chats { sink.yield(.messagesChanged(chat)) }
        if needsReply || channels[channel.remoteIdentity] !== channel { scheduleSyncHint() }
        if more { try? await channel.send(Self.encode(.syncRequest(after: upTo))) }
    }
}

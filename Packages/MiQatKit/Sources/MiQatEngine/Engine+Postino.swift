import CryptoKit
import Foundation
import MiQatCore
import MiQatCrypto
import MiQatNet

/// The postino: a friend who agreed to hold sealed envelopes for their contacts.
/// When I can't reach someone, I leave what I owe them with up to two postini online now;
/// a postino hands envelopes over when the recipient connects to it. Envelopes are HPKE-sealed
/// to the recipient's device key and signed by me, so the postino can't read or forge them.
/// The direct path stays in charge: the message stays pending until the recipient acks it to me.
extension Engine {
    static let postinoBudget = 50 * 1024 * 1024
    static let postiniPerMessage = 2

    public func setActsAsPostino(_ value: Bool) async {
        actsAsPostino = value
        for channel in channels.values where channel.remoteIdentity != account?.identity.publicKey {
            try? await channel.send(Self.encode(.postino(available: value)))
        }
    }

    /// Acks travel on the channel when there is one; acks for frames opened from an
    /// envelope wait until the sender and I are connected.
    func acknowledge(_ ids: [UUID], to contact: IdentityKey, over channel: SecureChannel?) async {
        guard let channel else {
            // Bounded: an ack that doesn't fit is only a resend later, already deduplicated by id.
            pendingAcks[contact, default: []] = Array((pendingAcks[contact, default: []] + ids).suffix(1000))
            return
        }
        guard channel.supportsCompactV1 else {
            try? await channel.sendFrame(.ack(ids))
            return
        }
        // One timer from the first receipt, never reset by a continuous stream.
        pendingAcks[contact, default: []].append(contentsOf: ids)
        if pendingAcks[contact, default: []].count >= Self.maxIDsPerFrame {
            await flushAcks(to: contact, over: channel)
        } else if ackTimers[contact] == nil {
            ackTimers[contact] = Task {
                try? await Task.sleep(for: .milliseconds(20))
                guard !Task.isCancelled else { return }
                ackTimers[contact] = nil
                if let current = channels[contact] { await flushAcks(to: contact, over: current) }
            }
        }
    }

    func flushAcks(to contact: IdentityKey, over channel: SecureChannel) async {
        ackTimers.removeValue(forKey: contact)?.cancel()
        guard let ids = pendingAcks.removeValue(forKey: contact), !ids.isEmpty else { return }
        for start in stride(from: 0, to: ids.count, by: Self.maxIDsPerFrame) {
            let end = min(start + Self.maxIDsPerFrame, ids.count)
            try? await channel.sendFrame(.ack(Array(ids[start..<end])))
        }
    }

    // MARK: Sender

    /// Leaves sealed copies of what I owe `recipient` with postini that are online.
    func deposit(_ pending: [Message], _ outbox: [OutboxItem], for recipient: IdentityKey) async {
        guard let account, channels[recipient] == nil else { return }
        let carriers = postini.filter { $0 != recipient && channels[$0] != nil }.prefix(Self.postiniPerMessage)
        guard !carriers.isEmpty,
              let contact = try? await store.contacts().first(where: { $0.id == recipient }),
              !contact.deviceKeys.isEmpty else { return }
        var payloads: [(id: UUID, payload: Data, message: UUID?)] = []
        for message in pending where !deposited.contains(message.id) {
            payloads.append((message.id, Self.encode(.message(WireMessage(message))), message.id))
        }
        for item in outbox where !deposited.contains(item.id) {
            payloads.append((item.id, item.payload, item.message))
        }
        for (id, payload, message) in payloads where payload.count <= SealedEnvelope.maxPayload {
            deposited.insert(id)
            for deviceKey in contact.deviceKeys.prefix(4) {
                // A fresh prekey of that device if I have one, so the envelope dies with the prekey.
                let prekey = contact.prekeys.first { $0.deviceKey == deviceKey && $0.isUsable() }
                guard let envelope = try? SealedEnvelope.seal(payload, from: account.identity, to: recipient,
                                                              deviceKey: prekey?.publicKey ?? deviceKey)
                else { continue }
                for carrier in carriers {
                    guard let channel = channels[carrier] else { continue }
                    let op = UUID()
                    if let message { depositOps[op] = message }
                    try? await channel.send(Self.encode(.relayDeposit(op: op, envelope: envelope)))
                }
            }
        }
    }

    /// Called for every ack: a postino holding one of my messages turns it "via a friend".
    func relayAcknowledged(_ ops: [UUID]) async {
        var changed: Set<IdentityKey> = []
        for op in ops {
            guard let messageID = depositOps.removeValue(forKey: op),
                  var message = try? await store.message(id: messageID),
                  message.status == .pending else { continue }
            message.status = .viaRelay
            try? await store.save(message)
            changed.insert(message.contact)
        }
        for contact in changed { emit(.messagesChanged(contact)) }
    }

    /// When a postino appears, deposit for everyone I can't reach.
    func depositForUnreachable() async {
        guard let contacts = try? await store.contacts() else { return }
        let me = account?.identity.publicKey
        for contact in contacts where contact.id != me && channels[contact.id] == nil {
            let pending = (try? await store.pendingMessages(to: contact.id)) ?? []
            let outbox = (try? await store.outbox(for: contact.id)) ?? []
            if !pending.isEmpty || !outbox.isEmpty { await deposit(pending, outbox, for: contact.id) }
        }
    }

    // MARK: Postino

    func holdForContact(_ envelope: SealedEnvelope, from sender: IdentityKey, op: UUID,
                        over channel: SecureChannel) async {
        // Seven days as promised, plus a day of clock skew: an envelope can't claim the space for longer.
        guard actsAsPostino, envelope.senderIdentity == sender, envelope.expires > .now,
              envelope.expires < .now.addingTimeInterval(8 * 24 * 3600),
              envelope.ciphertext.count <= SealedEnvelope.maxPayload + 64, envelope.isSignatureValid,
              envelope.recipient.count == 32 else { return }
        let recipient = IdentityKey(rawValue: envelope.recipient)
        // Only for someone I can meet: one of my contacts.
        guard let contacts = try? await store.contacts(), contacts.contains(where: { $0.id == recipient }),
              let usage = try? await store.relayUsage(), usage + envelope.size <= Self.postinoBudget,
              let data = try? JSONEncoder.wire.encode(envelope) else { return }
        do {
            try await store.holdRelay(data, id: envelope.id, recipient: recipient, expires: envelope.expires)
        } catch { return }
        try? await channel.sendFrame(.ack([op]))
        if let recipientChannel = channels[recipient] {
            // The backlog was flushed on connect. Forward just this deposit.
            await deliver(envelope, to: recipient, over: recipientChannel)
        } else {
            // Go and find the recipient rather than wait for it to call: retries back off up to a minute.
            Task { await self.connect(to: recipient) }
        }
    }

    /// One envelope per frame, removed once the recipient acks it.
    func deliverHeld(to recipient: IdentityKey, over channel: SecureChannel) async {
        guard let held = try? await store.heldRelays(for: recipient, now: .now) else { return }
        for data in held {
            guard let envelope = try? JSONDecoder.wire.decode(SealedEnvelope.self, from: data) else { continue }
            await deliver(envelope, to: recipient, over: channel)
        }
    }

    private func deliver(_ envelope: SealedEnvelope, to recipient: IdentityKey, over channel: SecureChannel) async {
        guard channels[recipient] === channel, deliveryOps[recipient]?.values.contains(envelope.id) != true else { return }
        let op = UUID()
        deliveryOps[recipient, default: [:]][op] = envelope.id
        do {
            try await channel.send(Self.encode(.relayDelivery(op: op, envelopes: [envelope])))
        } catch {
            deliveryOps[recipient]?[op] = nil
        }
    }

    func deliveryAcknowledged(_ ops: [UUID], by recipient: IdentityKey) async {
        let ids = ops.compactMap { deliveryOps[recipient]?.removeValue(forKey: $0) }
        try? await store.removeRelays(ids: ids)
    }

    // MARK: Recipient

    func openDelivered(_ envelopes: [SealedEnvelope], op: UUID, from postino: IdentityKey,
                       over channel: SecureChannel) async {
        guard let account else { return }
        let me = account.identity.publicKey
        let known = Set(((try? await store.contacts()) ?? []).map(\.id))
        let prekeys = (try? await store.myPrekeys()) ?? []
        for envelope in envelopes {
            guard let sender = envelope.senderIdentity, known.contains(sender) || isGroupMate(sender) else { continue }
            let key: Curve25519.KeyAgreement.PrivateKey?
            if envelope.deviceKey == account.device.agreementKey.publicKey.rawRepresentation {
                key = account.device.agreementKey
            } else {
                key = prekeys.first { $0.publicKey == envelope.deviceKey }
                    .flatMap { try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: $0.privateKey) }
            }
            guard let key, let payload = try? envelope.open(with: key, as: me) else { continue }
            await handle(payload, from: sender, channel: nil)
        }
        try? await channel.sendFrame(.ack([op]))
    }

    private func isGroupMate(_ id: IdentityKey) -> Bool {
        groupStates.values.contains { $0.isMember(id) }
    }
}

extension WireFrame {
    /// What may be sealed in an envelope: content and its acks-by-op, never live-session traffic.
    var canTravelByPostino: Bool {
        switch self {
        case .message, .groupMessage, .reaction, .edit, .delete, .read, .groupChain: true
        default: false
        }
    }
}

// MARK: Prekeys

extension Engine {
    /// Makes a new prekey once a week and forgets private prekeys older than three weeks.
    func currentPrekey() async -> SignedPrekey? {
        if let prekeyTask { return await prekeyTask.value }
        let task = Task { await self.makeCurrentPrekey() }
        prekeyTask = task
        let prekey = await task.value
        prekeyTask = nil
        return prekey
    }

    private func makeCurrentPrekey() async -> SignedPrekey? {
        guard let account else { return nil }
        let now = Date.now
        let mine = (try? await store.myPrekeys()) ?? []
        if let newest = mine.first, now.timeIntervalSince(newest.created) < SignedPrekey.rotation {
            return try? SignedPrekey.create(publicKey: newest.publicKey, device: account.device,
                                            identity: account.identity, created: newest.created)
        }
        let key = Curve25519.KeyAgreement.PrivateKey()
        let created = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded())
        try? await store.saveMyPrekey(publicKey: key.publicKey.rawRepresentation,
                                      privateKey: key.rawRepresentation, created: created)
        try? await store.deleteMyPrekeys(olderThan: now.addingTimeInterval(-SignedPrekey.retention))
        return try? SignedPrekey.create(publicKey: key.publicKey.rawRepresentation, device: account.device,
                                        identity: account.identity, created: created)
    }

    func sendPrekey(over channel: SecureChannel) async {
        guard let prekey = await currentPrekey() else { return }
        try? await channel.send(Self.encode(.prekey(prekey)))
    }

    /// Keeps a contact's prekey if its identity signed it for one of its known devices.
    func receivePrekey(_ prekey: SignedPrekey, from id: IdentityKey) async {
        guard prekey.isValid(for: id), prekey.publicKey.count == 32,
              var contact = try? await store.contacts().first(where: { $0.id == id }),
              contact.deviceKeys.contains(prekey.deviceKey),
              !contact.prekeys.contains(prekey) else { return }
        contact.prekeys = [prekey]
        try? await store.save(contact)
    }
}

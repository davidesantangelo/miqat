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
        if let channel {
            try? await channel.send(Self.encode(.ack(ids)))
        } else {
            pendingAcks[contact, default: []] += ids
        }
    }

    func flushAcks(to contact: IdentityKey, over channel: SecureChannel) async {
        guard let ids = pendingAcks.removeValue(forKey: contact), !ids.isEmpty else { return }
        try? await channel.send(Self.encode(.ack(ids)))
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
                guard let envelope = try? SealedEnvelope.seal(payload, from: account.identity, to: recipient,
                                                              deviceKey: deviceKey) else { continue }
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
        guard actsAsPostino, envelope.senderIdentity == sender, envelope.expires > .now,
              envelope.ciphertext.count <= SealedEnvelope.maxPayload + 64, envelope.isSignatureValid,
              envelope.recipient.count == 32 else { return }
        let recipient = IdentityKey(rawValue: envelope.recipient)
        // Only for someone I can meet: one of my contacts.
        guard let contacts = try? await store.contacts(), contacts.contains(where: { $0.id == recipient }),
              let usage = try? await store.relayUsage(), usage + envelope.size <= Self.postinoBudget,
              let data = try? JSONEncoder.wire.encode(envelope) else { return }
        try? await store.holdRelay(data, id: envelope.id, recipient: recipient, expires: envelope.expires)
        try? await channel.send(Self.encode(.ack([op])))
        if let recipientChannel = channels[recipient] { await deliverHeld(to: recipient, over: recipientChannel) }
    }

    /// One envelope per frame, removed once the recipient acks it.
    func deliverHeld(to recipient: IdentityKey, over channel: SecureChannel) async {
        guard let held = try? await store.heldRelays(for: recipient, now: .now) else { return }
        for data in held {
            guard let envelope = try? JSONDecoder.wire.decode(SealedEnvelope.self, from: data) else { continue }
            let op = UUID()
            deliveryOps[op] = envelope.id
            try? await channel.send(Self.encode(.relayDelivery(op: op, envelopes: [envelope])))
        }
    }

    func deliveryAcknowledged(_ ops: [UUID]) async {
        let ids = ops.compactMap { deliveryOps.removeValue(forKey: $0) }
        try? await store.removeRelays(ids: ids)
    }

    // MARK: Recipient

    func openDelivered(_ envelopes: [SealedEnvelope], op: UUID, from postino: IdentityKey,
                       over channel: SecureChannel) async {
        guard let account else { return }
        let me = account.identity.publicKey
        let known = Set(((try? await store.contacts()) ?? []).map(\.id))
        for envelope in envelopes {
            guard let sender = envelope.senderIdentity, known.contains(sender) || isGroupMate(sender),
                  let payload = try? envelope.open(with: account.device, as: me) else { continue }
            await handle(payload, from: sender, channel: nil)
        }
        try? await channel.send(Self.encode(.ack([op])))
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

import Foundation
import MiQatCore
import MiQatCrypto
import MiQatNet
import MiQatStore
import Network

public enum EngineEvent: Sendable {
    case contactsChanged
    case messagesChanged(IdentityKey)
    case presenceChanged(IdentityKey, online: Bool)
    case reachabilityChanged(Reachability)
    case groupsChanged
    /// A new incoming message, for notifications.
    case messageReceived(Message)
    case downloadFailed(String)
}

/// What travels inside a secure channel. Every frame except `ack` carries an id the receiver acks.
enum WireFrame: Codable, Sendable {
    case message(WireMessage)
    case ack([UUID])
    case read(op: UUID, ids: [UUID])
    case reaction(op: UUID, message: UUID, emoji: String, added: Bool)
    case edit(op: UUID, message: UUID, text: String, editedAt: Date)
    case delete(op: UUID, message: UUID)
    /// Where the sender can be reached now. Idempotent, so it is never acked.
    case address(AddressRecord)
    /// A group's whole operation chain, sent to every member after each change.
    case groupChain(op: UUID, chain: [GroupOperation])
    case groupMessage(op: UUID, group: UUID, message: WireMessage)
    /// A contact telling me which of my Macs it has seen, so my Macs can find each other.
    case devices(keys: [Data], endpoints: [Endpoint])
    /// Between my own Macs: "send me your changes after this point", the answer, and "I have news".
    case syncRequest(after: UInt64)
    case syncBatch(items: [SyncItem], upTo: UInt64, more: Bool)
    case syncHint
    /// File transfer: the receiver asks for a window of bytes, the sender streams it in chunks.
    case fileRequest(file: UUID, offset: UInt64, length: UInt64)
    case fileChunk(file: UUID, offset: UInt64, data: Data)
    case fileUnavailable(file: UUID)
    /// Postino: whether I hold envelopes for my contacts, a deposit, and a delivery.
    case postino(available: Bool)
    case relayDeposit(op: UUID, envelope: SealedEnvelope)
    case relayDelivery(op: UUID, envelopes: [SealedEnvelope])
    /// My device's current prekey, for envelopes left with a postino.
    case prekey(SignedPrekey)
}

enum SyncItem: Codable, Sendable {
    case message(Message)
    case contact(Contact)
    case group([GroupOperation])
}

struct WireMessage: Codable, Sendable {
    var id: UUID
    var text: String
    var sentAt: Date
    var lamport: UInt64
    var replyTo: UUID?
    var attachment: Attachment?
    var preview: LinkPreview?
}

/// Orchestrates connections, delivery, retries and acks. The UI talks only to this.
public actor Engine {
    let store: MessageStore
    var clock = LamportClock()
    private var restoredClock = false
    var account: LocalAccount?
    private var listener: PeerListener?
    private var browser: PeerBrowser?
    var channels: [IdentityKey: SecureChannel] = [:]
    var groupStates: [UUID: GroupState] = [:]
    var syncHintTask: Task<Void, Never>?
    /// Postino state: whether I hold envelopes for others, who does, and what is in flight.
    var actsAsPostino = false
    var postini: Set<IdentityKey> = []
    var deposited: Set<UUID> = []
    var depositOps: [UUID: UUID] = [:]
    var deliveryOps: [IdentityKey: [UUID: UUID]] = [:]
    /// The prekey being made, so that channels opening at once share one new prekey.
    var prekeyTask: Task<SignedPrekey?, Never>?
    var pendingAcks: [IdentityKey: [UUID]] = [:]
    var ackTimers: [IdentityKey: Task<Void, Never>] = [:]
    private var connecting: Set<IdentityKey> = []
    /// When each live channel was registered, to tell a simultaneous open from a reconnect.
    private var channelSince: [IdentityKey: ContinuousClock.Instant] = [:]
    /// Incoming handshakes in progress, capped so a flood of silent connections can't pile up.
    private var handshakes = 0
    static let maxHandshakes = 32
    private var nearby: [IdentityKey: NWEndpoint] = [:]
    private var retryDelay: [IdentityKey: Duration] = [:]
    private var retryTasks: [IdentityKey: Task<Void, Never>] = [:]
    static let maxRetryDelay: Duration = .seconds(60)
    public private(set) var listeningPort: UInt16?
    /// What the home router said about reachability from the internet.
    public private(set) var reachability = Reachability()
    private var mappingTask: Task<Void, Never>?
    private var mappingReported = false
    static let mappingRenewal: Duration = .seconds(30 * 60)
    /// Whether to tell contacts when their messages have been read.
    public var sendsReadReceipts = true

    public nonisolated let events: AsyncStream<EngineEvent>
    let sink: AsyncStream<EngineEvent>.Continuation

    /// Where attachment files live, one folder per attachment.
    public nonisolated let attachmentsDirectory: URL
    var downloads: [UUID: Download] = [:]
    var requestedDownloads: [UUID: IdentityKey] = [:]
    var downloadsAutomatically = false
    /// Whether the sender fetches a preview of the first link in a message.
    public var sendsLinkPreviews = false

    public init(store: MessageStore, attachmentsDirectory: URL? = nil) {
        self.store = store
        self.attachmentsDirectory = attachmentsDirectory
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("MiQat-\(UUID().uuidString)")
        (events, sink) = AsyncStream.makeStream(of: EngineEvent.self)
    }

    // MARK: Lifecycle

    /// Starts listening for peers and, if `bonjour` is true, advertising and browsing on the LAN.
    /// With `portMapping`, it also asks the router to open the port and renews the mapping.
    @discardableResult
    public func start(account: LocalAccount, port: UInt16? = nil, bonjour: Bool = true,
                      portMapping: Bool = true) async throws -> UInt16 {
        self.account = account
        let id = account.identity.publicKey.rawValue.base64URLEncoded
        let listener = try PeerListener(
            port: port,
            bonjourName: bonjour ? "MiQat \(id.prefix(10))" : nil,
            txt: [MiQatNet.identityTXTKey: id,
                  MiQatNet.deviceTXTKey: account.device.agreementKey.publicKey.rawRepresentation.base64URLEncoded]
        )
        let actualPort = try await listener.start()
        self.listener = listener
        listeningPort = actualPort

        Task { [weak self] in
            for await connection in listener.connections {
                guard let engine = self else { return }
                Task { await engine.accept(connection) }
            }
        }

        if bonjour {
            let browser = PeerBrowser()
            browser.start()
            self.browser = browser
            Task { [weak self] in
                for await peers in browser.peers {
                    guard let engine = self else { return }
                    await engine.updateNearby(peers)
                }
            }
        }

        if portMapping {
            mappingTask = Task { [weak self] in
                let mapper = RouterPortMapper()
                while !Task.isCancelled {
                    let result = await mapper.map(port: actualPort)
                    guard let engine = self else { return }
                    await engine.updateReachability(result)
                    try? await Task.sleep(for: Engine.mappingRenewal)
                }
            }
        }

        await loadGroups()
        Task { await self.connectToAll() }
        return actualPort
    }

    public func stop() {
        mappingTask?.cancel()
        mappingTask = nil
        listener?.cancel()
        browser?.cancel()
        for channel in channels.values { channel.close() }
        channels.removeAll()
        for task in retryTasks.values { task.cancel() }
        retryTasks.removeAll()
        retryDelay.removeAll()
        for timer in ackTimers.values { timer.cancel() }
        ackTimers.removeAll()
        pendingAcks.removeAll()
        downloads.removeAll()
        requestedDownloads.removeAll()
        deliveryOps.removeAll()
        // A stopped engine neither dials out nor accepts, even if a retry was already scheduled.
        account = nil
    }

    /// Endpoints to put in an invite or an address record: the LAN and IPv6 ones, then the router mapping.
    public func localEndpoints() -> [Endpoint] {
        guard let listeningPort else { return [] }
        var endpoints = LocalAddresses.endpoints(port: listeningPort)
        if let mapped = reachability.publicEndpoint, !endpoints.contains(mapped) {
            endpoints.append(mapped)
        }
        return endpoints
    }

    func updateReachability(_ result: Reachability) async {
        // The first result is always reported, even if nothing could be mapped.
        guard result != reachability || !mappingReported else { return }
        mappingReported = true
        reachability = result
        emit(.reachabilityChanged(result))
        // Contacts online now learn the new address; the rest get it when they next connect.
        for channel in channels.values { await sendAddress(over: channel) }
    }

    private func sendAddress(over channel: SecureChannel) async {
        guard let account,
              let record = try? AddressRecord.create(identity: account.identity, endpoints: localEndpoints())
        else { return }
        try? await channel.send(Self.encode(.address(record)))
    }

    /// Applies a signed address record if it is newer than the last one seen from that contact.
    /// Older endpoints stay at the end of the list as a fallback.
    private func apply(_ record: AddressRecord, from id: IdentityKey) async {
        guard record.isValid(for: id),
              var contact = try? await store.contacts().first(where: { $0.id == id }),
              record.sequence > contact.addressSequence else { return }
        var endpoints = record.endpoints
        for old in contact.endpoints where !endpoints.contains(old) { endpoints.append(old) }
        contact.endpoints = Array(endpoints.prefix(8))
        contact.addressSequence = record.sequence
        try? await store.save(contact)
        emit(.contactsChanged)
    }

    public var onlineContacts: Set<IdentityKey> { Set(channels.keys) }

    // MARK: Contacts and messages

    /// Sending can precede start(), so restore the clock on the first send.
    func nextLamport() async throws -> UInt64 {
        if !restoredClock {
            let stored = try await store.maxLamport()
            // Another send or receive may have advanced the clock during the read.
            clock = LamportClock(value: max(clock.value, LamportClock.bounded(stored)))
            restoredClock = true
        }
        return clock.tick()
    }

    public func contacts() async throws -> [Contact] { try await store.contacts() }

    public func messages(with contact: IdentityKey) async throws -> [Message] {
        try await store.messages(with: contact)
    }

    /// One page of a chat: the newest `limit` messages older than `before`, oldest first.
    public func messages(with contact: IdentityKey, limit: Int, before: Message? = nil) async throws -> [Message] {
        try await store.messages(with: contact, limit: limit, before: before)
    }

    /// Adds (or updates) the contact described by a verified invite, then tries to connect.
    @discardableResult
    public func addContact(from invite: Invite) async throws -> Contact {
        let contact = invite.contact
        try await store.save(contact)
        emit(.contactsChanged)
        if account != nil {
            Task { await self.connect(to: contact.id) }
        }
        return contact
    }

    /// Records that I compared this contact's safety number in person or over a call.
    public func markVerified(_ id: IdentityKey) async throws {
        guard var contact = try await store.contacts().first(where: { $0.id == id }), !contact.isVerified else { return }
        contact.isVerified = true
        try await store.save(contact)
        emit(.contactsChanged)
    }

    /// Stores the message and sends it now if the contact is connected, otherwise on the next connection.
    @discardableResult
    public func send(_ text: String, to contact: IdentityKey, replyTo: UUID? = nil,
                     attachment: Attachment? = nil) async throws -> Message {
        try Self.checkFits(.message(WireMessage(Message(contact: contact, direction: .outgoing, text: text,
                                                            lamport: 0, replyTo: replyTo, attachment: attachment))))
        let preview = await linkPreview(for: text)
        let lamport = try await nextLamport()
        var message = Message(contact: contact, direction: .outgoing, text: text, lamport: lamport,
                              replyTo: replyTo, attachment: attachment, linkPreview: preview)
        // A preview that would push the frame over the limit is left out.
        if (try? Self.checkFits(.message(WireMessage(message)))) == nil { message.linkPreview = nil }
        try await store.save(message)
        emit(.messagesChanged(contact))
        if let channel = channels[contact] {
            try? await channel.sendFrame(.message(WireMessage(message)))
        } else {
            Task { await self.connect(to: contact) }
        }
        return message
    }

    public func setSendsReadReceipts(_ value: Bool) { sendsReadReceipts = value }

    public func unreadCounts() async throws -> [IdentityKey: Int] { try await store.unreadCounts() }

    public func search(_ query: String) async throws -> [Message] { try await store.search(query) }

    public func message(id: UUID) async throws -> Message? { try await store.message(id: id) }

    /// Toggles my reaction on a message and tells the contact.
    public func toggleReaction(_ emoji: String, on messageID: UUID) async throws {
        guard let me = account?.identity.publicKey,
              var message = try await store.message(id: messageID), !message.isDeleted else { return }
        let added = message.toggleReaction(emoji, from: me)
        try await store.save(message)
        emit(.messagesChanged(message.contact))
        for recipient in recipients(of: message) {
            let op = UUID()
            try await enqueue(.reaction(op: op, message: messageID, emoji: emoji, added: added), id: op, to: recipient)
        }
    }

    /// Edits one of my messages, here and on the contact's Mac.
    public func edit(_ messageID: UUID, text: String) async throws {
        guard var message = try await store.message(id: messageID),
              message.direction == .outgoing, !message.isDeleted else { return }
        try Self.checkFits(.edit(op: UUID(), message: messageID, text: text, editedAt: .now))
        message.text = text
        message.editedAt = .now
        try await store.save(message)
        emit(.messagesChanged(message.contact))
        for recipient in recipients(of: message) {
            let op = UUID()
            try await enqueue(.edit(op: op, message: messageID, text: text, editedAt: message.editedAt!),
                              id: op, to: recipient)
        }
    }

    /// Deletes a message. Mine are deleted for everyone; theirs only here.
    public func delete(_ messageID: UUID) async throws {
        guard var message = try await store.message(id: messageID), !message.isDeleted else { return }
        message.isDeleted = true
        message.text = ""
        message.reactions = []
        message.isUnread = false
        if let attachment = message.attachment {
            downloads[attachment.id] = nil
            requestedDownloads[attachment.id] = nil
            try? FileManager.default.removeItem(at: folder(for: attachment))
        }
        message.attachment = nil
        message.linkPreview = nil
        try await store.save(message)
        emit(.messagesChanged(message.contact))
        if message.direction == .outgoing {
            for recipient in recipients(of: message) {
                let op = UUID()
                try await enqueue(.delete(op: op, message: messageID), id: op, to: recipient)
            }
        }
    }

    /// Marks a chat as read and, if enabled, sends a read receipt.
    public func markRead(_ contact: IdentityKey) async throws {
        let unread = try await store.markAllRead(with: contact)
        guard !unread.isEmpty else { return }
        emit(.messagesChanged(contact))
        if sendsReadReceipts {
            // In frames of at most 500 ids, so a long backlog still fits in one frame each.
            for start in stride(from: 0, to: unread.count, by: Self.maxIDsPerFrame) {
                let op = UUID()
                let ids = Array(unread[start..<min(start + Self.maxIDsPerFrame, unread.count)])
                try await enqueue(.read(op: op, ids: ids), id: op, to: contact)
            }
        }
    }

    /// Stores a control frame in the outbox and sends it now if possible.
    func enqueue(_ frame: WireFrame, id: UUID, to contact: IdentityKey, message: UUID? = nil) async throws {
        let payload = Self.encode(frame)
        try await store.enqueue(OutboxItem(id: id, contact: contact, payload: payload, message: message))
        if let channel = channels[contact] {
            try? await channel.sendFrame(frame, json: payload)
        } else {
            Task { await self.connect(to: contact) }
        }
    }

    // MARK: Connections

    func connectToAll() async {
        guard let contacts = try? await store.contacts() else { return }
        for contact in contacts {
            Task { await self.connect(to: contact.id) }
        }
    }

    /// Tries Bonjour first, then the contact's known endpoints, with each of its device keys.
    public func connect(to id: IdentityKey) async {
        // Reserve the dial before the first suspension: a burst of sends shares one connection.
        guard let account, channels[id] == nil, connecting.insert(id).inserted else { return }
        defer { connecting.remove(id) }
        guard let contact = try? await store.contacts().first(where: { $0.id == id }),
              channels[id] == nil, self.account != nil else { return }

        var targets: [() -> FramedConnection] = []
        if let endpoint = nearby[id] {
            targets.append { FramedConnection(endpoint: endpoint) }
        }
        for endpoint in contact.endpoints.prefix(8) {
            targets.append { FramedConnection(host: endpoint.host, port: endpoint.port) }
        }
        // Every address is tried at once and the first to answer gets the handshake, so a dead
        // address doesn't hold up a live one. Only one handshake runs: two finished handshakes
        // would leave the other Mac holding the channel this one throws away.
        let keys = Array(contact.deviceKeys.prefix(4))
        if let channel = await dial(targets, keys: keys, expecting: id, account: account,
                                   introduction: contact.introduction) {
            await register(channel)
            return
        }
        await scheduleRetry(for: id)
    }

    /// Finds the first address that accepts a TCP connection, then runs the handshake there with
    /// each device key. Other addresses are tried one by one only if that fails.
    private func dial(_ targets: [() -> FramedConnection], keys: [Data], expecting id: IdentityKey,
                      account: LocalAccount, introduction: Introduction?) async -> SecureChannel? {
        let probes = targets.map { $0() }
        guard let first = await Self.firstReady(probes) else { return nil }
        let order = [first] + targets.indices.filter { $0 != first }
        for (n, index) in order.enumerated() {
            for (k, deviceKey) in keys.enumerated() {
                let connection: FramedConnection
                if n == 0 && k == 0 {
                    connection = probes[index]
                } else {
                    connection = targets[index]()
                    do { try await connection.start(timeout: .seconds(5)) } catch { connection.cancel(); continue }
                }
                do {
                    let channel = try await Self.withDeadline(on: connection) {
                        try await SecureChannel.initiate(over: connection, account: account,
                                                         remoteDeviceKey: deviceKey, introduction: introduction)
                    }
                    guard channel.remoteIdentity == id else { channel.close(); continue }
                    return channel
                } catch {
                    connection.cancel()
                }
            }
        }
        return nil
    }

    /// Starts every connection and returns the index of the first one ready; the rest are closed.
    static func firstReady(_ connections: [FramedConnection]) async -> Int? {
        guard !connections.isEmpty else { return nil }
        let race = ReadyRace(count: connections.count)
        return await withCheckedContinuation { continuation in
            race.start(continuation)
            for (index, connection) in connections.enumerated() {
                Task {
                    do {
                        try await connection.start(timeout: .seconds(5))
                        if !race.won(index) { connection.cancel() }
                    } catch {
                        connection.cancel()
                        race.failed()
                    }
                }
            }
        }
    }

    /// Closes the connection if the handshake hasn't finished in time, so a silent peer can't hold it open.
    static func withDeadline<T: Sendable>(on connection: FramedConnection, seconds: Int = 10,
                                          _ body: @Sendable () async throws -> T) async throws -> T {
        let timer = Task {
            try await Task.sleep(for: .seconds(seconds))
            connection.cancel()
        }
        defer { timer.cancel() }
        return try await body()
    }

    /// Retries with exponential backoff (1 s up to 60 s) while messages are waiting for this contact.
    /// Also while I hold envelopes for this contact as a postino: they are only delivered over a channel.
    private func scheduleRetry(for id: IdentityKey) async {
        guard account != nil else { return }
        let pending = (try? await store.pendingMessages(to: id)) ?? []
        let outbox = (try? await store.outbox(for: id)) ?? []
        let held = actsAsPostino ? ((try? await store.heldRelays(for: id, now: .now)) ?? []) : []
        let holding = !held.isEmpty
        guard !pending.isEmpty || !outbox.isEmpty || holding || requestedDownloads.values.contains(id) else { return }
        await deposit(pending, outbox, for: id)
        // Multiple sends can fail while another retry is asleep or while depositing.
        guard account != nil, channels[id] == nil, retryTasks[id] == nil else { return }
        let delay = retryDelay[id] ?? .seconds(1)
        retryDelay[id] = min(delay * 2, Self.maxRetryDelay)
        retryTasks[id] = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            retryTasks[id] = nil
            await self.connect(to: id)
        }
    }

    func accept(_ connection: FramedConnection) async {
        guard let account, handshakes < Self.maxHandshakes else { connection.cancel(); return }
        handshakes += 1
        defer { handshakes -= 1 }
        do {
            try await connection.start()
            let channel = try await Self.withDeadline(on: connection) {
                try await SecureChannel.accept(over: connection, account: account) { id, introduction in
                    await self.admits(id, introduction: introduction)
                }
            }
            let id = channel.remoteIdentity
            // My own identity on another device is a sibling Mac; the same device is a loop.
            guard channel.remoteDeviceKey != account.device.agreementKey.publicKey.rawRepresentation
            else { channel.close(); return }
            if id == account.identity.publicKey {
                await rememberSiblings([channel.remoteDeviceKey], endpoints: [])
                await register(channel)
                return
            }

            // Admitted above: a contact, or a stranger with an introduction from my invite.
            let existing = try await store.contacts().first(where: { $0.id == id })
            var contact = existing ?? Contact(id: id, displayName: String(channel.remoteName.prefix(64)))
            if !contact.deviceKeys.contains(channel.remoteDeviceKey) {
                contact.deviceKeys.append(channel.remoteDeviceKey)
            }
            if existing == nil || existing?.deviceKeys != contact.deviceKeys {
                try await store.save(contact)
                emit(.contactsChanged)
            }
            await register(channel)
        } catch {
            connection.cancel()
        }
    }

    /// My own Macs and my contacts get in; a stranger only with an introduction from my invite.
    /// My device key is no secret (Bonjour shows it on the LAN), so the handshake alone isn't enough.
    func admits(_ id: IdentityKey, introduction: Introduction?) async -> Bool {
        guard let account else { return false }
        if id == account.identity.publicKey { return true }
        if (try? await store.contacts().contains(where: { $0.id == id })) == true { return true }
        return introduction?.isValid(for: account.identity) ?? false
    }

    func updateNearby(_ peers: [PeerBrowser.Peer]) async {
        var found: [IdentityKey: NWEndpoint] = [:]
        let me = account?.identity.publicKey
        let myDevice = account?.device.agreementKey.publicKey.rawRepresentation
        for peer in peers where peer.identityKey.count == 32 {
            let id = IdentityKey(rawValue: peer.identityKey)
            if id == me {
                // Another Mac signed in to my account, or this Mac's own advertisement.
                guard let device = peer.deviceKey, device != myDevice else { continue }
                await rememberSiblings([device], endpoints: [])
            }
            found[id] = peer.endpoint
        }
        nearby = found
        let known = Set((try? await store.contacts())?.map(\.id) ?? [])
        for id in found.keys where known.contains(id) && channels[id] == nil {
            Task { await self.connect(to: id) }
        }
    }

    private func register(_ channel: SecureChannel) async {
        let id = channel.remoteIdentity
        if let old = channels[id], old !== channel {
            // Both Macs dialed each other at the same moment: both sides keep the same channel,
            // the one opened by the smaller device key. Otherwise the new channel replaces the old.
            let fresh = channelSince[id].map { ContinuousClock.now - $0 < .seconds(5) } ?? false
            if fresh, old.remoteDeviceKey == channel.remoteDeviceKey, prefers(old, over: channel) {
                channel.close()
                return
            }
            old.close()
            clearTransfers(for: id)
        }
        channels[id] = channel
        channelSince[id] = .now
        retryTasks.removeValue(forKey: id)?.cancel()
        retryDelay[id] = nil
        emit(.presenceChanged(id, online: true))
        await sendAddress(over: channel)
        Task { await self.receiveLoop(channel) }
        if id == account?.identity.publicKey {
            await requestSync(over: channel)
        } else {
            await tellDevices(over: channel, about: id)
            try? await channel.send(Self.encode(.postino(available: actsAsPostino)))
            await sendPrekey(over: channel)
            await deliverHeld(to: id, over: channel)
            await flushAcks(to: id, over: channel)
            await flushPending(to: id)
            await resumeDownloads(from: id)
        }
    }

    private func prefers(_ a: SecureChannel, over b: SecureChannel) -> Bool {
        guard let mine = account?.device.agreementKey.publicKey.rawRepresentation else { return false }
        let openerA = a.isInitiator ? mine : a.remoteDeviceKey
        let openerB = b.isInitiator ? mine : b.remoteDeviceKey
        return openerA.lexicographicallyPrecedes(openerB)
    }

    private func receiveLoop(_ channel: SecureChannel) async {
        while true {
            do {
                let data = try await channel.receive()
                await handle(data, from: channel.remoteIdentity, channel: channel)
            } catch {
                break
            }
        }
        channel.close()
        if channels[channel.remoteIdentity] === channel {
            channels[channel.remoteIdentity] = nil
            clearTransfers(for: channel.remoteIdentity)
            emit(.presenceChanged(channel.remoteIdentity, online: false))
            // Whatever was sent but not acked before the drop goes out again once the contact is back.
            await scheduleRetry(for: channel.remoteIdentity)
        }
    }

    /// Requests belong to the old connection. Partial files and unacknowledged
    /// envelopes stay on disk and are picked up when the new channel registers.
    private func clearTransfers(for peer: IdentityKey) {
        downloads = downloads.filter { $0.value.peer != peer }
        deliveryOps[peer] = nil
    }

    /// Handles a frame from a live channel, or (with no channel) one opened from a postino envelope.
    func handle(_ data: Data, from contact: IdentityKey, channel: SecureChannel?) async {
        guard let frame = LiveFrame.decode(data, compact: channel?.supportsCompactV1 == true) else { return }
        // Frames opened from an envelope get their acks through the outbox instead of the channel.
        guard channel != nil || frame.canTravelByPostino else { return }
        switch frame {
        case .message(let received):
            // Malformed: acked so the sender stops retrying, but dropped.
            guard var wire = received.checked else {
                await acknowledge([received.id], to: contact, over: channel)
                return
            }
            clock.observe(wire.lamport)
            // A resend of a message we already have keeps its local state (read, reactions).
            if (try? await store.message(id: wire.id)) == nil {
                wire.attachment = await unusedAttachment(wire.attachment)
                await showDirectChat(with: contact)
                let message = Message(id: wire.id, contact: contact, direction: .incoming, text: wire.text,
                                      sentAt: wire.sentAt, lamport: wire.lamport, status: .delivered,
                                      replyTo: wire.replyTo, isUnread: true,
                                      attachment: wire.attachment?.announced, linkPreview: wire.preview)
                try? await store.save(message)
                emit(.messageReceived(message))
                await startDownload(of: message, from: contact)
            }
            await acknowledge([wire.id], to: contact, over: channel)

        case .ack(let ids):
            let acked = Set(ids.prefix(1000))
            // A contact can only clear what was queued for it.
            let mine = ((try? await store.outbox(for: contact)) ?? []).filter { acked.contains($0.id) }
            let groupMessages = Set(mine.compactMap(\.message))
            try? await store.removeOutbox(ids: mine.map(\.id))
            await markDeliveredIfComplete(groupMessages)
            await relayAcknowledged(Array(acked))
            await deliveryAcknowledged(Array(acked), by: contact)
            for id in acked {
                guard var message = try? await store.message(id: id),
                      message.contact == contact, message.direction == .outgoing,
                      message.status.rank < Message.Status.delivered.rank
                else { continue }
                message.status = .delivered
                try? await store.save(message)
            }

        case .read(let op, let ids):
            for id in ids.prefix(1000) {
                guard var message = try? await store.message(id: id),
                      message.contact == contact, message.direction == .outgoing else { continue }
                message.status = .read
                try? await store.save(message)
            }
            await acknowledge([op], to: contact, over: channel)

        case .reaction(let op, let messageID, let emoji, let added):
            if emoji.count <= 4, emoji.utf8.count <= 32,
               var message = try? await store.message(id: messageID), mayReact(contact, to: message) {
                message.setReaction(emoji, from: contact, added: added)
                try? await store.save(message)
            }
            await acknowledge([op], to: contact, over: channel)

        case .edit(let op, let messageID, let text, let editedAt):
            // Only the author can edit: the message must have come from this contact.
            if var message = try? await store.message(id: messageID),
               message.contact == contact, message.direction == .incoming, !message.isDeleted,
               text.utf8.count <= WireMessage.maxText,
               // An old edit replayed (a postino can hold one for days) never undoes a newer one.
               editedAt >= (message.editedAt ?? message.sentAt) {
                message.text = text
                message.editedAt = editedAt
                try? await store.save(message)
            }
            await acknowledge([op], to: contact, over: channel)

        case .delete(let op, let messageID):
            if var message = try? await store.message(id: messageID),
               message.contact == contact, message.direction == .incoming {
                message.isDeleted = true
                message.text = ""
                message.reactions = []
                message.isUnread = false
                if let attachment = message.attachment {
                    downloads[attachment.id] = nil
                    requestedDownloads[attachment.id] = nil
                    try? FileManager.default.removeItem(at: folder(for: attachment))
                }
                message.attachment = nil
                message.linkPreview = nil
                try? await store.save(message)
            }
            await acknowledge([op], to: contact, over: channel)
        case .address(let record):
            await apply(record, from: contact)
            return
        case .groupChain(let op, let chain):
            await receiveGroupChain(chain, from: contact)
            await acknowledge([op], to: contact, over: channel)
            return
        case .fileRequest(let file, let offset, let length):
            if let channel { await serveFile(file, offset: offset, length: length, over: channel) }
            return
        case .fileChunk(let file, let offset, let data):
            await receiveChunk(of: file, offset: offset, data: data, from: contact)
            return
        case .fileUnavailable(let file):
            if downloads[file]?.peer == contact { downloadFailed(file) }
            return
        case .prekey(let prekey):
            await receivePrekey(prekey, from: contact)
            return
        case .postino(let available):
            if available {
                postini.insert(contact)
                await depositForUnreachable()
            } else {
                postini.remove(contact)
            }
            return
        case .relayDeposit(let op, let envelope):
            if let channel { await holdForContact(envelope, from: contact, op: op, over: channel) }
            return
        case .relayDelivery(let op, let envelopes):
            if let channel { await openDelivered(envelopes, op: op, from: contact, over: channel) }
            return
        case .devices(let keys, let endpoints):
            await rememberSiblings(Array(keys.filter { $0.count == 32 }.prefix(8)), endpoints: Array(endpoints.prefix(8)))
            return
        case .syncRequest(let after):
            guard contact == account?.identity.publicKey else { return }
            if let channel { await answerSync(after: after, over: channel) }
            return
        case .syncBatch(let items, let upTo, let more):
            guard contact == account?.identity.publicKey else { return }
            if let channel { await applySync(items, upTo: upTo, more: more, from: channel) }
            return
        case .syncHint:
            guard contact == account?.identity.publicKey else { return }
            if let channel { await requestSync(over: channel) }
            return
        case .groupMessage(let op, let group, let wire):
            // Unknown group or sender: no ack, so the sender keeps it and retries after the chain arrives.
            guard await receiveGroupMessage(wire, in: group, from: contact) else { return }
            await acknowledge([op], to: contact, over: channel)
            return
        }
        emit(.messagesChanged(contact))
    }

    private func flushPending(to contact: IdentityKey) async {
        guard let channel = channels[contact],
              let pending = try? await store.pendingMessages(to: contact) else { return }
        for message in pending {
            try? await channel.sendFrame(.message(WireMessage(message)))
        }
        for item in (try? await store.outbox(for: contact)) ?? [] {
            if channel.supportsCompactV1, let frame = try? JSONDecoder.wire.decode(WireFrame.self, from: item.payload) {
                try? await channel.sendFrame(frame, json: item.payload)
            } else {
                try? await channel.send(item.payload)
            }
        }
    }

    static func encode(_ frame: WireFrame) -> Data {
        (try? JSONEncoder.wire.encode(frame)) ?? Data()
    }
}

extension WireMessage {
    static let maxText = 60_000

    /// The message as received, or nil if a field is out of bounds. Bounds the Lamport time and
    /// drops a link preview that isn't a web link, so a click can't open a local file or app.
    var checked: WireMessage? {
        guard text.utf8.count <= Self.maxText else { return nil }
        if let attachment {
            guard attachment.size <= Attachment.maxSize, attachment.sha256.count == 32,
                  attachment.name.utf8.count <= 1024, attachment.type.utf8.count <= 256 else { return nil }
        }
        var copy = self
        copy.lamport = LamportClock.bounded(lamport)
        if let preview, !preview.isSafe { copy.preview = nil }
        return copy
    }

    init(_ message: Message) {
        self.init(id: message.id, text: message.text, sentAt: message.sentAt, lamport: message.lamport,
                  replyTo: message.replyTo, attachment: message.attachment?.announced, preview: message.linkPreview)
    }
}

extension JSONEncoder {
    static var wire: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        // "/" as is, not "\/": code and links stay smaller on the wire.
        encoder.outputFormatting = .withoutEscapingSlashes
        return encoder
    }
}

extension Engine {
    /// The largest frame a channel can carry: one Noise transport message, minus its tag.
    static let maxFramePayload = FramedConnection.maxFrame - 16
    static let maxIDsPerFrame = 500

    /// Throws if the frame could never be sent, so the user hears about it instead of waiting forever.
    static func checkFits(_ frame: WireFrame) throws {
        switch frame {
        case .message(let wire), .groupMessage(_, _, let wire):
            guard wire.text.utf8.count <= WireMessage.maxText else { throw EngineError.messageTooLong }
        case .edit(_, _, let text, _):
            guard text.utf8.count <= WireMessage.maxText else { throw EngineError.messageTooLong }
        default: break
        }
        guard encode(frame).count <= maxFramePayload else { throw EngineError.messageTooLong }
    }

    /// An attachment announced with the id of a file this Mac already has for another message is dropped:
    /// files live in a folder named by that id, and a contact must not be able to replace or delete mine.
    func unusedAttachment(_ attachment: Attachment?) async -> Attachment? {
        guard let attachment else { return nil }
        return (try? await store.message(withAttachment: attachment.id)) == nil ? attachment : nil
    }

    /// Someone I only know from a group wrote to me directly: their chat shows up in the list.
    func showDirectChat(with contact: IdentityKey) async {
        guard var known = try? await store.contacts().first(where: { $0.id == contact }), known.isGroupOnly,
              contact != account?.identity.publicKey else { return }
        known.isGroupOnly = false
        try? await store.save(known)
        emit(.contactsChanged)
    }
}

extension JSONDecoder {
    static var wire: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }
}

/// The first connection to report ready wins. Resumes with nil once every connection failed.
final class ReadyRace: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Int?, Never>?
    private var remaining: Int
    private var decided = false

    init(count: Int) { remaining = count }

    func start(_ continuation: CheckedContinuation<Int?, Never>) {
        lock.withLock { self.continuation = continuation }
    }

    /// True if this index won.
    func won(_ index: Int) -> Bool {
        let winner: CheckedContinuation<Int?, Never>? = lock.withLock {
            guard !decided else { return nil }
            decided = true
            defer { continuation = nil }
            return continuation
        }
        winner?.resume(returning: index)
        return winner != nil
    }

    func failed() {
        let loser: CheckedContinuation<Int?, Never>? = lock.withLock {
            remaining -= 1
            guard remaining == 0, !decided else { return nil }
            decided = true
            defer { continuation = nil }
            return continuation
        }
        loser?.resume(returning: nil)
    }
}

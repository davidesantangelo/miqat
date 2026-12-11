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
}

/// What travels inside a secure channel.
enum WireFrame: Codable, Sendable {
    case message(WireMessage)
    case ack([UUID])
}

struct WireMessage: Codable, Sendable {
    var id: UUID
    var text: String
    var sentAt: Date
    var lamport: UInt64
}

/// Orchestrates connections, delivery, retries and acks. The UI talks only to this.
public actor Engine {
    private let store: MessageStore
    private var clock = LamportClock()
    private var account: LocalAccount?
    private var listener: PeerListener?
    private var browser: PeerBrowser?
    private var channels: [IdentityKey: SecureChannel] = [:]
    private var connecting: Set<IdentityKey> = []
    private var nearby: [IdentityKey: NWEndpoint] = [:]
    private var retryDelay: [IdentityKey: Duration] = [:]
    static let maxRetryDelay: Duration = .seconds(60)
    public private(set) var listeningPort: UInt16?

    public nonisolated let events: AsyncStream<EngineEvent>
    private let sink: AsyncStream<EngineEvent>.Continuation

    public init(store: MessageStore) {
        self.store = store
        (events, sink) = AsyncStream.makeStream(of: EngineEvent.self)
    }

    // MARK: Lifecycle

    /// Starts listening for peers and, if `bonjour` is true, advertising and browsing on the LAN.
    @discardableResult
    public func start(account: LocalAccount, port: UInt16? = nil, bonjour: Bool = true) async throws -> UInt16 {
        self.account = account
        let id = account.identity.publicKey.rawValue.base64URLEncoded
        let listener = try PeerListener(
            port: port,
            bonjourName: bonjour ? "MiQat \(id.prefix(10))" : nil,
            txt: [MiQatNet.identityTXTKey: id]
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

        Task { await self.connectToAll() }
        return actualPort
    }

    public func stop() {
        listener?.cancel()
        browser?.cancel()
        for channel in channels.values { channel.close() }
        channels.removeAll()
    }

    /// Endpoints to put in an invite.
    public func localEndpoints() -> [Endpoint] {
        guard let listeningPort else { return [] }
        return LocalAddresses.endpoints(port: listeningPort)
    }

    public var onlineContacts: Set<IdentityKey> { Set(channels.keys) }

    // MARK: Contacts and messages

    public func contacts() async throws -> [Contact] { try await store.contacts() }

    public func messages(with contact: IdentityKey) async throws -> [Message] {
        try await store.messages(with: contact)
    }

    /// Adds (or updates) the contact described by a verified invite, then tries to connect.
    @discardableResult
    public func addContact(from invite: Invite) async throws -> Contact {
        let contact = invite.contact
        try await store.save(contact)
        sink.yield(.contactsChanged)
        if account != nil {
            Task { await self.connect(to: contact.id) }
        }
        return contact
    }

    /// Stores the message and sends it now if the contact is connected, otherwise on the next connection.
    @discardableResult
    public func send(_ text: String, to contact: IdentityKey) async throws -> Message {
        let message = Message(contact: contact, direction: .outgoing, text: text, lamport: clock.tick())
        try await store.save(message)
        sink.yield(.messagesChanged(contact))
        if let channel = channels[contact] {
            try? await channel.send(Self.encode(.message(WireMessage(message))))
        } else {
            Task { await self.connect(to: contact) }
        }
        return message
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
        guard let account, channels[id] == nil, !connecting.contains(id),
              let contact = try? await store.contacts().first(where: { $0.id == id })
        else { return }
        connecting.insert(id)
        defer { connecting.remove(id) }

        var targets: [() -> FramedConnection] = []
        if let endpoint = nearby[id] {
            targets.append { FramedConnection(endpoint: endpoint) }
        }
        for endpoint in contact.endpoints {
            targets.append { FramedConnection(host: endpoint.host, port: endpoint.port) }
        }

        for makeConnection in targets {
            for deviceKey in contact.deviceKeys {
                let connection = makeConnection()
                do {
                    try await connection.start(timeout: .seconds(5))
                    let channel = try await SecureChannel.initiate(over: connection, account: account,
                                                                   remoteDeviceKey: deviceKey)
                    guard channel.remoteIdentity == id else { channel.close(); continue }
                    await register(channel)
                    return
                } catch {
                    connection.cancel()
                }
            }
        }
        await scheduleRetry(for: id)
    }

    /// Retries with exponential backoff (1 s up to 60 s) while messages are waiting for this contact.
    private func scheduleRetry(for id: IdentityKey) async {
        guard let messages = try? await store.messages(with: id),
              messages.contains(where: { $0.direction == .outgoing && $0.status == .pending })
        else { return }
        let delay = retryDelay[id] ?? .seconds(1)
        retryDelay[id] = min(delay * 2, Self.maxRetryDelay)
        Task {
            try? await Task.sleep(for: delay)
            await self.connect(to: id)
        }
    }

    func accept(_ connection: FramedConnection) async {
        guard let account else { connection.cancel(); return }
        do {
            try await connection.start()
            let channel = try await SecureChannel.accept(over: connection, account: account)
            let id = channel.remoteIdentity
            guard id != account.identity.publicKey else { channel.close(); return }

            // A peer that completed the handshake holds our invite: add or update it as a contact.
            let existing = try await store.contacts().first(where: { $0.id == id })
            var contact = existing ?? Contact(id: id, displayName: channel.remoteName)
            if !contact.deviceKeys.contains(channel.remoteDeviceKey) {
                contact.deviceKeys.append(channel.remoteDeviceKey)
            }
            if existing == nil || existing?.deviceKeys != contact.deviceKeys {
                try await store.save(contact)
                sink.yield(.contactsChanged)
            }
            await register(channel)
        } catch {
            connection.cancel()
        }
    }

    func updateNearby(_ peers: [PeerBrowser.Peer]) async {
        var found: [IdentityKey: NWEndpoint] = [:]
        for peer in peers where peer.identityKey.count == 32 {
            found[IdentityKey(rawValue: peer.identityKey)] = peer.endpoint
        }
        nearby = found
        let known = Set((try? await store.contacts())?.map(\.id) ?? [])
        for id in found.keys where known.contains(id) && channels[id] == nil {
            Task { await self.connect(to: id) }
        }
    }

    private func register(_ channel: SecureChannel) async {
        let id = channel.remoteIdentity
        if let old = channels[id], old !== channel { old.close() }
        channels[id] = channel
        retryDelay[id] = nil
        sink.yield(.presenceChanged(id, online: true))
        Task { await self.receiveLoop(channel) }
        await flushPending(to: id)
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
            sink.yield(.presenceChanged(channel.remoteIdentity, online: false))
        }
    }

    private func handle(_ data: Data, from contact: IdentityKey, channel: SecureChannel) async {
        guard let frame = try? JSONDecoder.wire.decode(WireFrame.self, from: data) else { return }
        switch frame {
        case .message(let wire):
            clock.observe(wire.lamport)
            let message = Message(id: wire.id, contact: contact, direction: .incoming, text: wire.text,
                                  sentAt: wire.sentAt, lamport: wire.lamport, status: .delivered)
            try? await store.save(message)
            try? await channel.send(Self.encode(.ack([wire.id])))
            sink.yield(.messagesChanged(contact))
        case .ack(let ids):
            let acked = Set(ids)
            guard let messages = try? await store.messages(with: contact) else { return }
            for var message in messages where acked.contains(message.id) && message.direction == .outgoing
                && message.status == .pending {
                message.status = .delivered
                try? await store.save(message)
            }
            sink.yield(.messagesChanged(contact))
        }
    }

    private func flushPending(to contact: IdentityKey) async {
        guard let channel = channels[contact],
              let messages = try? await store.messages(with: contact) else { return }
        for message in messages where message.direction == .outgoing && message.status == .pending {
            try? await channel.send(Self.encode(.message(WireMessage(message))))
        }
    }

    static func encode(_ frame: WireFrame) -> Data {
        (try? JSONEncoder.wire.encode(frame)) ?? Data()
    }
}

extension WireMessage {
    init(_ message: Message) {
        self.init(id: message.id, text: message.text, sentAt: message.sentAt, lamport: message.lamport)
    }
}

extension JSONEncoder {
    static var wire: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }
}

extension JSONDecoder {
    static var wire: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }
}

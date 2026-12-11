import Foundation

/// Public identity of a user: their Ed25519 public key (32 bytes).
public struct IdentityKey: Hashable, Sendable, Codable {
    public let rawValue: Data

    public init(rawValue: Data) {
        precondition(rawValue.count == 32, "Ed25519 public keys are 32 bytes")
        self.rawValue = rawValue
    }
}

/// A network endpoint where a peer may be reachable.
public struct Endpoint: Hashable, Sendable, Codable {
    public enum Kind: String, Sendable, Codable { case lan, ipv6, ipv4Mapped, observed, manual }

    public let host: String
    public let port: UInt16
    public let kind: Kind

    public init(host: String, port: UInt16, kind: Kind) {
        self.host = host
        self.port = port
        self.kind = kind
    }
}

public struct Contact: Identifiable, Hashable, Sendable, Codable {
    public var id: IdentityKey
    public var displayName: String
    public var endpoints: [Endpoint]
    /// X25519 public keys of the contact's Macs, each certified by their identity.
    public var deviceKeys: [Data]
    public var isVerified: Bool
    /// Sequence number of the newest signed address record applied to `endpoints`.
    public var addressSequence: UInt64
    /// Known only as a member of a shared group: kept out of the chat list until there is a direct chat.
    public var isGroupOnly: Bool
    /// The newest signed prekey of each of the contact's devices, for sealing envelopes.
    public var prekeys: [SignedPrekey]
    /// From the contact's invite: shown on my first handshake so the contact accepts me.
    public var introduction: Introduction?

    public init(id: IdentityKey, displayName: String, endpoints: [Endpoint] = [],
                deviceKeys: [Data] = [], isVerified: Bool = false, addressSequence: UInt64 = 0,
                isGroupOnly: Bool = false, prekeys: [SignedPrekey] = [], introduction: Introduction? = nil) {
        self.introduction = introduction
        self.isGroupOnly = isGroupOnly
        self.prekeys = prekeys
        self.id = id
        self.displayName = displayName
        self.endpoints = endpoints
        self.deviceKeys = deviceKeys
        self.isVerified = isVerified
        self.addressSequence = addressSequence
    }
}

public struct Reaction: Hashable, Sendable, Codable {
    public let emoji: String
    public let sender: IdentityKey

    public init(emoji: String, sender: IdentityKey) {
        self.emoji = emoji
        self.sender = sender
    }
}

public struct Message: Identifiable, Hashable, Sendable, Codable {
    public enum Direction: String, Sendable, Codable { case outgoing, incoming }
    /// For outgoing messages: pending until acked, then delivered, then read (if the peer sends receipts).
    public enum Status: String, Sendable, Codable { case pending, delivered, read, viaRelay }

    public let id: UUID
    /// The other person in a direct chat. In a group chat: the author (me, for outgoing messages).
    public let contact: IdentityKey
    /// The group the message belongs to, or nil in a direct chat.
    public let group: UUID?
    public let direction: Direction
    public var text: String
    public let sentAt: Date
    public let lamport: UInt64
    public var status: Status
    public var replyTo: UUID?
    public var editedAt: Date?
    public var isDeleted: Bool
    /// Incoming messages not yet seen by the user.
    public var isUnread: Bool
    public var reactions: [Reaction]
    public var attachment: Attachment?
    public var linkPreview: LinkPreview?

    public init(id: UUID = UUID(), contact: IdentityKey, group: UUID? = nil, direction: Direction, text: String,
                sentAt: Date = .now, lamport: UInt64, status: Status = .pending,
                replyTo: UUID? = nil, editedAt: Date? = nil, isDeleted: Bool = false,
                isUnread: Bool = false, reactions: [Reaction] = [], attachment: Attachment? = nil,
                linkPreview: LinkPreview? = nil) {
        self.attachment = attachment
        self.linkPreview = linkPreview
        self.id = id
        self.contact = contact
        self.group = group
        self.direction = direction
        self.text = text
        self.sentAt = sentAt
        self.lamport = lamport
        self.status = status
        self.replyTo = replyTo
        self.editedAt = editedAt
        self.isDeleted = isDeleted
        self.isUnread = isUnread
        self.reactions = reactions
    }

    /// Adds the sender's reaction, or removes it if it is already there.
    public mutating func toggleReaction(_ emoji: String, from sender: IdentityKey) -> Bool {
        if let i = reactions.firstIndex(of: Reaction(emoji: emoji, sender: sender)) {
            reactions.remove(at: i)
            return false
        }
        reactions.append(Reaction(emoji: emoji, sender: sender))
        return true
    }

    public mutating func setReaction(_ emoji: String, from sender: IdentityKey, added: Bool) {
        let reaction = Reaction(emoji: emoji, sender: sender)
        reactions.removeAll { $0 == reaction }
        if added { reactions.append(reaction) }
    }
}

/// A control frame waiting to be delivered to a contact (reaction, edit, delete, read receipt).
public struct OutboxItem: Identifiable, Hashable, Sendable, Codable {
    public let id: UUID
    public let contact: IdentityKey
    public let payload: Data
    public let createdAt: Date
    /// The group message this item delivers, so the message turns delivered once every member has it.
    public let message: UUID?

    public init(id: UUID, contact: IdentityKey, payload: Data, createdAt: Date = .now, message: UUID? = nil) {
        self.id = id
        self.contact = contact
        self.message = message
        self.payload = payload
        self.createdAt = createdAt
    }
}

/// Lamport clock used to order messages independently of the Macs' wall clocks.
public struct LamportClock: Sendable {
    public private(set) var value: UInt64 = 0

    public init(value: UInt64 = 0) { self.value = value }

    /// Advance for a local event and return the new value.
    public mutating func tick() -> UInt64 {
        value = min(value + 1, Self.ceiling)
        return value
    }

    /// The largest value a peer can push the clock to. Far beyond any real use, and small
    /// enough that a hostile value can neither overflow the clock nor SQLite's signed integers.
    public static let ceiling: UInt64 = 1 << 52

    /// Merge a value received from a peer.
    public mutating func observe(_ remote: UInt64) {
        value = min(max(value, Self.bounded(remote)) + 1, Self.ceiling)
    }

    /// A peer's value, capped at the ceiling.
    public static func bounded(_ remote: UInt64) -> UInt64 { min(remote, ceiling) }
}

extension Message.Status {
    /// How far delivery got, so two copies of a message can keep the furthest.
    public var rank: Int {
        switch self {
        case .pending: 0
        case .viaRelay: 1
        case .delivered: 2
        case .read: 3
        }
    }
}

extension Message {
    /// Combines my copy of a message with the copy another of my Macs has.
    /// Delivery keeps the furthest state, deletion and reading stick, a later edit wins,
    /// and reactions follow the other copy.
    public func merged(with other: Message) -> Message {
        var result = self
        if other.status.rank > status.rank { result.status = other.status }
        result.isUnread = isUnread && other.isUnread
        if isDeleted || other.isDeleted {
            result.isDeleted = true
            result.text = ""
            result.reactions = []
            result.attachment = nil
            result.linkPreview = nil
            return result
        }
        // Each Mac keeps its own copy of the file: its progress is never taken from the other.
        if result.attachment == nil { result.attachment = other.attachment?.announced }
        if result.linkPreview == nil { result.linkPreview = other.linkPreview }
        if (other.editedAt ?? .distantPast) > (editedAt ?? .distantPast) {
            result.text = other.text
            result.editedAt = other.editedAt
        }
        result.reactions = other.reactions
        return result
    }
}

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

    public init(id: IdentityKey, displayName: String, endpoints: [Endpoint] = [],
                deviceKeys: [Data] = [], isVerified: Bool = false) {
        self.id = id
        self.displayName = displayName
        self.endpoints = endpoints
        self.deviceKeys = deviceKeys
        self.isVerified = isVerified
    }
}

public struct Message: Identifiable, Hashable, Sendable, Codable {
    public enum Direction: String, Sendable, Codable { case outgoing, incoming }
    public enum Status: String, Sendable, Codable { case pending, delivered, read, viaRelay }

    public let id: UUID
    public let contact: IdentityKey
    public let direction: Direction
    public let text: String
    public let sentAt: Date
    public let lamport: UInt64
    public var status: Status

    public init(id: UUID = UUID(), contact: IdentityKey, direction: Direction, text: String,
                sentAt: Date = .now, lamport: UInt64, status: Status = .pending) {
        self.id = id
        self.contact = contact
        self.direction = direction
        self.text = text
        self.sentAt = sentAt
        self.lamport = lamport
        self.status = status
    }
}

/// Lamport clock used to order messages independently of the Macs' wall clocks.
public struct LamportClock: Sendable {
    public private(set) var value: UInt64 = 0

    public init(value: UInt64 = 0) { self.value = value }

    /// Advance for a local event and return the new value.
    public mutating func tick() -> UInt64 {
        value += 1
        return value
    }

    /// Merge a value received from a peer.
    public mutating func observe(_ remote: UInt64) {
        value = max(value, remote) + 1
    }
}

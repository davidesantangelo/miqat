import CryptoKit
import Foundation
import MiQatCore

/// What a member needs to know to reach another member who may not be a contact yet.
public struct GroupMember: Codable, Sendable, Hashable {
    public let identityKey: Data
    public var displayName: String
    public var deviceKeys: [Data]
    public var endpoints: [Endpoint]

    public init(identityKey: Data, displayName: String, deviceKeys: [Data], endpoints: [Endpoint]) {
        self.identityKey = identityKey
        self.displayName = displayName
        self.deviceKeys = deviceKeys
        self.endpoints = endpoints
    }

    public init(_ contact: Contact) {
        self.init(identityKey: contact.id.rawValue, displayName: contact.displayName,
                  deviceKeys: contact.deviceKeys, endpoints: contact.endpoints)
    }

    public var id: IdentityKey { IdentityKey(rawValue: identityKey) }

    public var contact: Contact {
        Contact(id: id, displayName: displayName, endpoints: endpoints, deviceKeys: deviceKeys)
    }
}

/// One signed change to a group. Each operation names the hash of the previous one,
/// so the membership history is a hash chain that every member can check on its own.
public struct GroupOperation: Codable, Sendable, Hashable {
    public enum Change: Codable, Sendable, Hashable {
        case create(name: String, members: [GroupMember])
        case add([GroupMember])
        case remove(Data)
        case rename(String)
        case leave
    }

    public let group: UUID
    public let sequence: UInt64
    public let previous: Data
    public let author: Data
    public let change: Change
    public let date: Date
    public let signature: Data

    struct Signed: Codable {
        let domain: String
        let group: UUID
        let sequence: UInt64
        let previous: Data
        let author: Data
        let change: Change
        let date: Double
    }

    static func signedBytes(group: UUID, sequence: UInt64, previous: Data, author: Data, change: Change,
                            date: Date) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(Signed(domain: "miqat-group-v1", group: group, sequence: sequence,
                                         previous: previous, author: author, change: change,
                                         date: date.timeIntervalSince1970))
    }

    public static func create(group: UUID, sequence: UInt64, previous: Data, change: Change,
                              by identity: Identity, date: Date = .now) throws -> GroupOperation {
        let author = identity.publicKey.rawValue
        // Whole milliseconds, so the date survives JSON round trips bit for bit.
        let date = Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1000).rounded() / 1000)
        let bytes = try signedBytes(group: group, sequence: sequence, previous: previous, author: author,
                                    change: change, date: date)
        return GroupOperation(group: group, sequence: sequence, previous: previous, author: author, change: change,
                              date: date, signature: try identity.signingKey.signature(for: bytes))
    }

    public var isSignatureValid: Bool {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: author),
              let bytes = try? Self.signedBytes(group: group, sequence: sequence, previous: previous,
                                                author: author, change: change, date: date)
        else { return false }
        return key.isValidSignature(signature, for: bytes)
    }

    /// The hash the next operation must name as `previous`.
    public var hash: Data {
        var hasher = SHA256()
        hasher.update(data: signature)
        hasher.update(data: author)
        return Data(hasher.finalize())
    }
}

public enum GroupError: Error, Equatable {
    case emptyChain, badSignature, brokenChain, notAMember, notAllowed, tooManyMembers, wrongGroup
}

/// A group as the replay of its operation chain.
public struct GroupState: Sendable, Hashable, Identifiable {
    public static let maxMembers = 50

    public let id: UUID
    public private(set) var name: String
    /// Members in the order they joined; the creator is the admin.
    public private(set) var members: [GroupMember]
    public let admin: Data
    public private(set) var chain: [GroupOperation]

    public var head: Data { chain.last?.hash ?? Data() }
    public var sequence: UInt64 { chain.last?.sequence ?? 0 }
    public var memberIDs: [IdentityKey] { members.map(\.id) }

    public func isMember(_ id: IdentityKey) -> Bool { members.contains { $0.identityKey == id.rawValue } }

    /// Replays and checks a whole chain: signatures, links, and who may do what.
    public init(chain: [GroupOperation]) throws {
        guard let first = chain.first else { throw GroupError.emptyChain }
        guard first.sequence == 1, first.previous.isEmpty, first.isSignatureValid else { throw GroupError.badSignature }
        guard case .create(let name, let members) = first.change else { throw GroupError.brokenChain }
        id = first.group
        admin = first.author
        self.name = name
        var unique: [GroupMember] = []
        for member in members where !unique.contains(where: { $0.identityKey == member.identityKey }) {
            unique.append(member)
        }
        guard unique.contains(where: { $0.identityKey == first.author }) else { throw GroupError.notAMember }
        guard unique.count <= Self.maxMembers else { throw GroupError.tooManyMembers }
        self.members = unique
        self.chain = [first]
        for operation in chain.dropFirst() { try apply(operation) }
    }

    /// Applies the next operation of the chain.
    public mutating func apply(_ operation: GroupOperation) throws {
        guard operation.group == id else { throw GroupError.wrongGroup }
        guard operation.sequence == sequence + 1, operation.previous == head else { throw GroupError.brokenChain }
        guard operation.isSignatureValid else { throw GroupError.badSignature }
        guard members.contains(where: { $0.identityKey == operation.author }) else { throw GroupError.notAMember }
        switch operation.change {
        case .create:
            throw GroupError.brokenChain
        case .add(let added):
            for member in added where !members.contains(where: { $0.identityKey == member.identityKey }) {
                members.append(member)
            }
            guard members.count <= Self.maxMembers else { throw GroupError.tooManyMembers }
        case .remove(let key):
            // Only the admin removes others; anyone may remove themselves.
            guard operation.author == admin || operation.author == key else { throw GroupError.notAllowed }
            guard key != admin || operation.author == admin else { throw GroupError.notAllowed }
            members.removeAll { $0.identityKey == key }
        case .rename(let newName):
            name = newName
        case .leave:
            members.removeAll { $0.identityKey == operation.author }
        }
        chain.append(operation)
    }

    /// Builds, signs and applies the next operation.
    public mutating func perform(_ change: GroupOperation.Change, by identity: Identity) throws -> GroupOperation {
        let operation = try GroupOperation.create(group: id, sequence: sequence + 1, previous: head,
                                                  change: change, by: identity)
        try apply(operation)
        return operation
    }

    /// Creates a group with me and the given members.
    public static func create(name: String, me: GroupMember, members: [GroupMember],
                              by identity: Identity) throws -> GroupState {
        let operation = try GroupOperation.create(group: UUID(), sequence: 1, previous: Data(),
                                                  change: .create(name: name, members: [me] + members),
                                                  by: identity)
        return try GroupState(chain: [operation])
    }

    /// Picks between two valid histories of the same group: the longer one, or on a tie
    /// the one with the smaller head hash, so every member converges on the same chain.
    public static func preferred(_ a: GroupState, _ b: GroupState) -> GroupState {
        if a.chain.count != b.chain.count { return a.chain.count > b.chain.count ? a : b }
        return a.head.lexicographicallyPrecedes(b.head) ? a : b
    }
}

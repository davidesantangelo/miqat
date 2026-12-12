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

    /// Kept small: the whole chain travels in one 64 KB frame, so each card carries a short
    /// name and at most two endpoints (address records keep them fresh afterwards).
    public init(_ contact: Contact) {
        self.init(identityKey: contact.id.rawValue, displayName: String(contact.displayName.prefix(Self.maxName)),
                  deviceKeys: Array(contact.deviceKeys.prefix(4)), endpoints: Array(contact.endpoints.prefix(2)))
    }

    public static let maxName = 64

    /// Within the bounds every member checks, so a member can't bloat the chain for everyone.
    var isWellFormed: Bool {
        identityKey.count == 32 && displayName.count <= Self.maxName
            && deviceKeys.count <= 8 && endpoints.count <= 8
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
    case emptyChain, badSignature, brokenChain, notAMember, notAllowed, tooManyMembers, wrongGroup, malformed
}

/// A group as the replay of its operation chain.
public struct GroupState: Sendable, Hashable, Identifiable {
    public static let maxMembers = 50
    public static let maxName = 100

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
        guard name.count <= Self.maxName, unique.allSatisfy(\.isWellFormed) else { throw GroupError.malformed }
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
            guard added.allSatisfy(\.isWellFormed) else { throw GroupError.malformed }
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
            guard newName.count <= Self.maxName else { throw GroupError.malformed }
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

    /// Picks between two valid histories of the same group, the same way on every Mac.
    /// One extending the other wins. When they fork, the branch whose first differing change
    /// the admin made wins, otherwise the one whose first differing change has the smaller hash.
    /// Length never decides a fork: a removed member could otherwise build a longer branch
    /// from before the removal and take their place back.
    public static func preferred(_ a: GroupState, _ b: GroupState) -> GroupState {
        let common = zip(a.chain, b.chain).prefix { $0 == $1 }.count
        if common == b.chain.count { return a }
        if common == a.chain.count { return b }
        let x = a.chain[common], y = b.chain[common]
        let xAdmin = x.author == a.admin, yAdmin = y.author == b.admin
        if xAdmin != yAdmin { return xAdmin ? a : b }
        return x.hash.lexicographicallyPrecedes(y.hash) ? a : b
    }
}

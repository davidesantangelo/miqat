import Foundation
import MiQatCore
import Testing
@testable import MiQatCrypto

@Suite struct GroupStateTests {
    let alice = try! Identity(seed: .generate())
    let bob = try! Identity(seed: .generate())
    let carol = try! Identity(seed: .generate())

    func card(_ identity: Identity, _ name: String) -> GroupMember {
        GroupMember(identityKey: identity.publicKey.rawValue, displayName: name, deviceKeys: [Data([1])],
                    endpoints: [])
    }

    func makeGroup() throws -> GroupState {
        try GroupState.create(name: "Team", me: card(alice, "Alice"), members: [card(bob, "Bob")], by: alice)
    }

    @Test func creatorIsAdminAndMember() throws {
        let group = try makeGroup()
        #expect(group.name == "Team")
        #expect(group.memberIDs == [alice.publicKey, bob.publicKey])
        #expect(group.admin == alice.publicKey.rawValue)
        #expect(try GroupState(chain: group.chain) == group)
    }

    @Test func membersChangeThroughSignedOperations() throws {
        var group = try makeGroup()
        _ = try group.perform(.add([card(carol, "Carol")]), by: bob)
        _ = try group.perform(.rename("Team 2"), by: carol)
        _ = try group.perform(.remove(bob.publicKey.rawValue), by: alice)
        _ = try group.perform(.leave, by: carol)
        #expect(group.memberIDs == [alice.publicKey])
        #expect(group.name == "Team 2")

        // Every member replays the same chain to the same state.
        let decoded = try JSONDecoder().decode([GroupOperation].self, from: JSONEncoder().encode(group.chain))
        #expect(try GroupState(chain: decoded) == group)
    }

    @Test func onlyTheAdminRemovesOthers() throws {
        var group = try makeGroup()
        _ = try group.perform(.add([card(carol, "Carol")]), by: bob)
        #expect(throws: GroupError.notAllowed) { _ = try group.perform(.remove(carol.publicKey.rawValue), by: bob) }
        #expect(throws: GroupError.notAllowed) { _ = try group.perform(.remove(alice.publicKey.rawValue), by: bob) }
        _ = try group.perform(.remove(bob.publicKey.rawValue), by: bob)
        #expect(!group.isMember(bob.publicKey))
    }

    @Test func outsidersCannotChangeTheGroup() throws {
        var group = try makeGroup()
        #expect(throws: GroupError.notAMember) { _ = try group.perform(.rename("Mine"), by: carol) }
    }

    @Test func tamperedOrReorderedChainsAreRejected() throws {
        var group = try makeGroup()
        _ = try group.perform(.add([card(carol, "Carol")]), by: alice)
        _ = try group.perform(.rename("Renamed"), by: bob)

        var swapped = group.chain
        swapped.swapAt(1, 2)
        #expect(throws: GroupError.self) { _ = try GroupState(chain: swapped) }

        let forged = GroupOperation(group: group.id, sequence: 3, previous: group.chain[1].hash,
                                    author: bob.publicKey.rawValue, change: .rename("Forged"),
                                    date: group.chain[2].date, signature: group.chain[2].signature)
        #expect(throws: GroupError.badSignature) { _ = try GroupState(chain: Array(group.chain.prefix(2)) + [forged]) }
    }

    @Test func membershipIsCapped() throws {
        let many = (0..<GroupState.maxMembers).map { i in
            GroupMember(identityKey: Data(repeating: UInt8(i), count: 31) + Data([0xAA]), displayName: "\(i)",
                        deviceKeys: [], endpoints: [])
        }
        #expect(throws: GroupError.tooManyMembers) {
            _ = try GroupState.create(name: "Big", me: card(alice, "Alice"), members: many, by: alice)
        }
    }

    @Test func forksConvergeOnTheSameHistory() throws {
        let base = try makeGroup()
        var a = base, b = base
        _ = try a.perform(.rename("A"), by: alice)
        _ = try b.perform(.rename("B"), by: bob)
        #expect(GroupState.preferred(a, b) == GroupState.preferred(b, a))
        // A branch that only extends the other always wins.
        var c = a
        _ = try c.perform(.rename("A2"), by: alice)
        #expect(GroupState.preferred(a, c) == c)
        #expect(GroupState.preferred(c, a) == c)
    }

    @Test func aRemovedMemberCannotOutgrowTheRemoval() throws {
        let base = try makeGroup()
        var honest = base, fork = base
        _ = try honest.perform(.remove(bob.publicKey.rawValue), by: alice)
        // Bob forks from before his removal and makes his branch much longer.
        for n in 0..<5 { _ = try fork.perform(.rename("Bob's \(n)"), by: bob) }
        #expect(GroupState.preferred(honest, fork) == honest)
        #expect(GroupState.preferred(fork, honest) == honest)
        #expect(!honest.isMember(bob.publicKey))
    }

    @Test func oversizedChangesAreRejected() throws {
        var group = try makeGroup()
        #expect(throws: GroupError.malformed) {
            try group.perform(.rename(String(repeating: "x", count: 101)), by: bob)
        }
        let bloated = GroupMember(identityKey: carol.publicKey.rawValue, displayName: "Carol",
                                  deviceKeys: [Data([1])],
                                  endpoints: Array(repeating: Endpoint(host: "10.0.0.1", port: 1, kind: .lan), count: 9))
        #expect(throws: GroupError.malformed) { try group.perform(.add([bloated]), by: bob) }
    }
}

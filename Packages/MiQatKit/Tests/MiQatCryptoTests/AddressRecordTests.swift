import Foundation
import MiQatCore
import Testing
@testable import MiQatCrypto

@Suite struct AddressRecordTests {
    let identity = try! Identity(seed: .generate())
    let endpoints = [
        Endpoint(host: "192.168.1.20", port: 50123, kind: .lan),
        Endpoint(host: "203.0.113.7", port: 50123, kind: .ipv4Mapped),
    ]

    @Test func signedRecordVerifies() throws {
        let record = try AddressRecord.create(identity: identity, endpoints: endpoints, sequence: 42)
        #expect(record.isValid(for: identity.publicKey))
        let decoded = try JSONDecoder().decode(AddressRecord.self, from: JSONEncoder().encode(record))
        #expect(decoded == record)
        #expect(decoded.isValid(for: identity.publicKey))
    }

    @Test func recordFromAnotherIdentityIsRejected() throws {
        let other = try Identity(seed: .generate())
        let record = try AddressRecord.create(identity: other, endpoints: endpoints)
        #expect(!record.isValid(for: identity.publicKey))
    }

    @Test func tamperedRecordIsRejected() throws {
        let record = try AddressRecord.create(identity: identity, endpoints: endpoints, sequence: 7)
        let moved = AddressRecord(identityKey: record.identityKey,
                                  endpoints: [Endpoint(host: "198.51.100.9", port: 1, kind: .manual)],
                                  sequence: record.sequence, signature: record.signature)
        #expect(!moved.isValid(for: identity.publicKey))
        let replayed = AddressRecord(identityKey: record.identityKey, endpoints: record.endpoints,
                                     sequence: record.sequence + 1, signature: record.signature)
        #expect(!replayed.isValid(for: identity.publicKey))
    }

    @Test func defaultSequenceGrowsWithTime() throws {
        let first = try AddressRecord.create(identity: identity, endpoints: endpoints)
        #expect(first.sequence > 1_700_000_000_000)
    }
}

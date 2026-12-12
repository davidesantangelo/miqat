import Foundation
import Testing
@testable import MiQatNet

@Suite struct PeerHelloTests {
    private struct OriginalHello: Codable {
        let identityKey: Data
        let deviceCertificate: Data
        let displayName: String
    }

    @Test func olderHellosDefaultToJSONAndIgnoreTheNewField() throws {
        let old = OriginalHello(identityKey: Data(count: 32), deviceCertificate: Data(count: 64), displayName: "Test")
        var hello = try JSONDecoder().decode(PeerHello.self, from: JSONEncoder().encode(old))
        #expect(hello.compactV1 == nil)
        hello.compactV1 = true
        let decoded = try JSONDecoder().decode(OriginalHello.self, from: JSONEncoder().encode(hello))
        #expect(decoded.identityKey == old.identityKey)
        #expect(decoded.deviceCertificate == old.deviceCertificate)
        #expect(decoded.displayName == old.displayName)
    }
}

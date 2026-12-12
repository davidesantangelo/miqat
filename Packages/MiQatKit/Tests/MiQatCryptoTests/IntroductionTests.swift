import Foundation
import MiQatCore
import Testing
@testable import MiQatCrypto

@Suite struct IntroductionTests {
    let seed = RecoverySeed.generate()

    @Test func inviteCarriesAnIntroductionOnlyItsIdentityAccepts() throws {
        let alice = try Identity(seed: seed)
        let invite = try Invite.parse(Invite.create(identity: alice, device: DeviceKey(), displayName: "Alice").link)
        let introduction = try #require(invite.contact.introduction)
        #expect(introduction.isValid(for: alice))
        // Alice's other Mac, restored from the same recovery key, accepts it too.
        #expect(introduction.isValid(for: try Identity(seed: seed)))
        #expect(!introduction.isValid(for: try Identity(seed: .generate())))
    }

    @Test func forgedOrExpiredIntroductionsFail() throws {
        let alice = try Identity(seed: seed)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let nonce = Data(repeating: 7, count: 16)
        let real = Introduction.create(identity: alice, nonce: nonce, expires: now.addingTimeInterval(60))
        #expect(real.isValid(for: alice, now: now))
        #expect(!real.isValid(for: alice, now: now.addingTimeInterval(61)))
        let stretched = Introduction(nonce: nonce, expires: now.addingTimeInterval(3600), token: real.token)
        #expect(!stretched.isValid(for: alice, now: now))
        let guessed = Introduction(nonce: nonce, expires: real.expires, token: Data(count: 32))
        #expect(!guessed.isValid(for: alice, now: now))
    }
}

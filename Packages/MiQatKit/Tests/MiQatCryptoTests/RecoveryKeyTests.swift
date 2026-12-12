import Foundation
import Testing
@testable import MiQatCrypto

@Suite struct RecoveryKeyTests {
    static let vectorSeed = try! RecoverySeed(bytes: Data(0..<32))
    static let vector = "000G40R40M30E209185GR38E1W8124GK2GAHC5RR34D1P70X3RFP63ED55KC8CV6"

    @Test func encodesAKnownVector() throws {
        #expect(RecoveryKey.string(for: Self.vectorSeed) == Self.vector)
        #expect(try RecoveryKey.seed(from: Self.vector) == Self.vectorSeed)
    }

    @Test func isOneStringOf64Characters() throws {
        for _ in 0..<50 {
            let seed = RecoverySeed.generate()
            let key = RecoveryKey.string(for: seed)
            #expect(key.count == 64)
            #expect(key.allSatisfy { RecoveryKey.alphabet.contains($0) })
            #expect(try RecoveryKey.seed(from: key) == seed)
        }
    }

    @Test func acceptsHowPeopleTypeIt() throws {
        let grouped = stride(from: 0, to: 64, by: 8).map { offset -> String in
            let start = Self.vector.index(Self.vector.startIndex, offsetBy: offset)
            return String(Self.vector[start..<Self.vector.index(start, offsetBy: 8)])
        }
        #expect(try RecoveryKey.seed(from: grouped.joined(separator: " ").lowercased()) == Self.vectorSeed)
        #expect(try RecoveryKey.seed(from: grouped.joined(separator: "-")) == Self.vectorSeed)
        // Crockford: O reads as 0.
        #expect(try RecoveryKey.seed(from: Self.vector.replacingOccurrences(of: "0", with: "O")) == Self.vectorSeed)
    }

    @Test func catchesMistakes() {
        var typo = Array(Self.vector)
        typo[20] = typo[20] == "A" ? "B" : "A"
        #expect(throws: RecoveryKeyError.badChecksum) { try RecoveryKey.seed(from: String(typo)) }
        #expect(throws: RecoveryKeyError.wrongLength(63)) { try RecoveryKey.seed(from: String(Self.vector.dropLast())) }
        #expect(throws: RecoveryKeyError.invalidCharacter("U")) {
            try RecoveryKey.seed(from: "U" + Self.vector.dropFirst())
        }
    }

    @Test func readsASavedFileAndTheOldWords() throws {
        let file = "MiQat recovery key\n\n\(Self.vector)\n\nKeep this file private.\n"
        #expect(try RecoveryKey.parse(file) == Self.vectorSeed)

        let words = Mnemonic.words(for: Self.vectorSeed)
        #expect(try RecoveryKey.parse(words.joined(separator: " ")) == Self.vectorSeed)
        #expect(throws: MnemonicError.wrongWordCount(23)) {
            try RecoveryKey.parse(words.dropLast().joined(separator: " "))
        }
    }

    @Test func restoresTheSameIdentityFromTheKey() throws {
        let (original, key) = try AccountStore(secrets: InMemorySecretStore()).create(displayName: "Davide")
        let restored = try AccountStore(secrets: InMemorySecretStore()).restore(recoveryKey: key, displayName: "Davide")
        #expect(restored.identity.publicKey == original.identity.publicKey)
    }
}

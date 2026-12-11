import Foundation
import Testing
@testable import MiQatCrypto

@Suite struct MnemonicTests {
    // 256-bit vectors from the BIP-39 reference test vectors.
    @Test func zeroEntropyVector() throws {
        let seed = try RecoverySeed(bytes: Data(repeating: 0x00, count: 32))
        let expected = Array(repeating: "abandon", count: 23) + ["art"]
        #expect(Mnemonic.words(for: seed) == expected)
    }

    @Test func allOnesEntropyVector() throws {
        let seed = try RecoverySeed(bytes: Data(repeating: 0xff, count: 32))
        let expected = Array(repeating: "zoo", count: 23) + ["vote"]
        #expect(Mnemonic.words(for: seed) == expected)
    }

    @Test func sevenFEntropyVector() throws {
        let seed = try RecoverySeed(bytes: Data(repeating: 0x7f, count: 32))
        let phrase = "legal winner thank year wave sausage worth useful legal winner thank year wave sausage worth useful legal winner thank year wave sausage worth title"
        #expect(Mnemonic.words(for: seed).joined(separator: " ") == phrase)
    }

    @Test func roundTrip() throws {
        for _ in 0..<20 {
            let seed = RecoverySeed.generate()
            let words = Mnemonic.words(for: seed)
            #expect(words.count == 24)
            #expect(try Mnemonic.seed(from: words) == seed)
        }
    }

    @Test func acceptsMessyInput() throws {
        let seed = RecoverySeed.generate()
        let phrase = "  " + Mnemonic.words(for: seed).map { $0.uppercased() }.joined(separator: ",\n ") + " "
        #expect(try Mnemonic.seed(from: phrase) == seed)
    }

    @Test func rejectsBadChecksum() throws {
        var words = Array(repeating: "abandon", count: 24) // checksum of zero entropy needs "art"
        words[23] = "abandon"
        #expect(throws: MnemonicError.badChecksum) { try Mnemonic.seed(from: words) }
    }

    @Test func rejectsUnknownWordAndWrongCount() {
        var words = Array(repeating: "abandon", count: 23) + ["notaword"]
        #expect(throws: MnemonicError.unknownWord("notaword")) { try Mnemonic.seed(from: words) }
        words = Array(repeating: "abandon", count: 12)
        #expect(throws: MnemonicError.wrongWordCount(12)) { try Mnemonic.seed(from: words) }
    }
}

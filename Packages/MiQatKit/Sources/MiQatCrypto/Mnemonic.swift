import CryptoKit
import Foundation

public enum MnemonicError: Error, Equatable {
    case wrongWordCount(Int)
    case unknownWord(String)
    case badChecksum
}

/// Encodes a 256-bit recovery seed as 24 words from the BIP-39 English list, and back.
///
/// Only the BIP-39 entropy encoding is used (entropy + SHA-256 checksum, 11 bits per word).
/// MiQat derives its identity from the entropy with HKDF, not with BIP-39's PBKDF2 seed.
public enum Mnemonic {
    public static let wordCount = 24

    public static let wordlist: [String] = {
        guard let url = Bundle.module.url(forResource: "bip39-english", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8)
        else { fatalError("BIP-39 word list missing from the MiQatCrypto bundle") }
        let words = text.split(whereSeparator: \.isNewline).map(String.init)
        precondition(words.count == 2048, "BIP-39 word list must have 2048 words")
        return words
    }()

    static let indexByWord: [String: Int] = Dictionary(
        uniqueKeysWithValues: wordlist.enumerated().map { ($0.element, $0.offset) }
    )

    public static func words(for seed: RecoverySeed) -> [String] {
        let checksum = checksumByte(seed.bytes)
        let bytes = [UInt8](seed.bytes) + [checksum] // 264 bits
        var words: [String] = []
        words.reserveCapacity(wordCount)
        for wordIndex in 0..<wordCount {
            var value = 0
            for bit in 0..<11 {
                let bitIndex = wordIndex * 11 + bit
                let byte = bytes[bitIndex / 8]
                let isSet = (byte >> UInt8(7 - bitIndex % 8)) & 1
                value = (value << 1) | Int(isSet)
            }
            words.append(wordlist[value])
        }
        return words
    }

    public static func seed(from phrase: String) throws -> RecoverySeed {
        try seed(from: phrase.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init))
    }

    public static func seed(from words: [String]) throws -> RecoverySeed {
        let normalized = words
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard normalized.count == wordCount else { throw MnemonicError.wrongWordCount(normalized.count) }

        var bytes = [UInt8](repeating: 0, count: 33)
        for (wordIndex, word) in normalized.enumerated() {
            guard let value = indexByWord[word] else { throw MnemonicError.unknownWord(word) }
            for bit in 0..<11 where (value >> (10 - bit)) & 1 == 1 {
                let bitIndex = wordIndex * 11 + bit
                bytes[bitIndex / 8] |= UInt8(1) << UInt8(7 - bitIndex % 8)
            }
        }
        let entropy = Data(bytes[0..<32])
        guard checksumByte(entropy) == bytes[32] else { throw MnemonicError.badChecksum }
        return try RecoverySeed(bytes: entropy)
    }

    /// First byte of SHA-256: the 8 checksum bits for 256 bits of entropy.
    static func checksumByte(_ entropy: Data) -> UInt8 {
        Array(SHA256.hash(data: entropy))[0]
    }
}

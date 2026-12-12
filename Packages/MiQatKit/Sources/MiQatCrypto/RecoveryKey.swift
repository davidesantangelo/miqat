import CryptoKit
import Foundation

public enum RecoveryKeyError: Error, Equatable {
    case wrongLength(Int)
    case invalidCharacter(Character)
    case badChecksum
}

/// The recovery seed as one 64-character string, the form the user saves.
///
/// The string is Crockford Base32 (digits and capital letters without I, L, O and U) of the 32-byte seed followed by
/// the first 8 bytes of its SHA-256: 40 bytes, 5 bits per character. The checksum catches a mistyped or missing
/// character instead of quietly restoring a different identity.
public enum RecoveryKey {
    public static let length = 64
    static let checksumLength = 8
    static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    static let valueByCharacter: [Character: UInt8] = {
        var map: [Character: UInt8] = [:]
        for (value, character) in alphabet.enumerated() { map[character] = UInt8(value) }
        // Crockford's reading of look-alike characters.
        map["O"] = 0
        map["I"] = 1
        map["L"] = 1
        return map
    }()

    public static func string(for seed: RecoverySeed) -> String {
        let bytes = [UInt8](seed.bytes) + checksum(seed.bytes)
        var characters: [Character] = []
        characters.reserveCapacity(length)
        for index in 0..<length {
            var value = 0
            for bit in 0..<5 {
                let bitIndex = index * 5 + bit
                value = (value << 1) | Int((bytes[bitIndex / 8] >> UInt8(7 - bitIndex % 8)) & 1)
            }
            characters.append(alphabet[value])
        }
        return String(characters)
    }

    /// Reads a key typed or pasted by the user: case, spaces and dashes don't matter.
    public static func seed(from text: String) throws -> RecoverySeed {
        let characters = text.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        guard characters.count == length else { throw RecoveryKeyError.wrongLength(characters.count) }
        var bytes = [UInt8](repeating: 0, count: length * 5 / 8)
        for (index, character) in characters.enumerated() {
            guard let value = valueByCharacter[character] else { throw RecoveryKeyError.invalidCharacter(character) }
            for bit in 0..<5 where (value >> UInt8(4 - bit)) & 1 == 1 {
                let bitIndex = index * 5 + bit
                bytes[bitIndex / 8] |= 1 << UInt8(7 - bitIndex % 8)
            }
        }
        let seedBytes = Data(bytes[0..<32])
        guard checksum(seedBytes) == Array(bytes[32...]) else { throw RecoveryKeyError.badChecksum }
        return try RecoverySeed(bytes: seedBytes)
    }

    /// Accepts the key on its own, a saved key file (the key on a line of its own), or the 24 words of
    /// earlier versions of MiQat.
    public static func parse(_ text: String) throws -> RecoverySeed {
        let tokens = text.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map { $0.lowercased() }
        if tokens.count > 1, tokens.allSatisfy({ Mnemonic.indexByWord[$0] != nil }) {
            return try Mnemonic.seed(from: tokens)
        }
        do {
            return try seed(from: text)
        } catch {
            for line in text.split(whereSeparator: \.isNewline) {
                if let found = try? Self.seed(from: String(line)) { return found }
            }
            throw error
        }
    }

    static func checksum(_ seed: Data) -> [UInt8] {
        Array(SHA256.hash(data: seed).prefix(checksumLength))
    }
}

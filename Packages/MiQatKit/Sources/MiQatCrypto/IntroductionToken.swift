import CryptoKit
import Foundation
import MiQatCore

extension Identity {
    /// Key for introduction tokens: the same on every Mac of this identity, never sent anywhere.
    var introductionKey: SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: signingKey.rawRepresentation),
                               info: Data("miqat-introduction-v1".utf8), outputByteCount: 32)
    }
}

extension Introduction {
    static func message(nonce: Data, expires: Date) -> Data {
        let seconds = Int64(expires.timeIntervalSince1970.rounded()).bigEndian
        return Data("miqat-introduction-v1".utf8) + nonce + withUnsafeBytes(of: seconds) { Data($0) }
    }

    public static func create(identity: Identity, nonce: Data, expires: Date) -> Introduction {
        let expires = Date(timeIntervalSince1970: expires.timeIntervalSince1970.rounded())
        let mac = HMAC<SHA256>.authenticationCode(for: message(nonce: nonce, expires: expires),
                                                  using: identity.introductionKey)
        return Introduction(nonce: nonce, expires: expires, token: Data(mac))
    }

    /// Made by this identity and not expired. The comparison takes constant time.
    public func isValid(for identity: Identity, now: Date = .now) -> Bool {
        guard expires > now, nonce.count == 16, token.count == 32 else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(token, authenticating: Self.message(nonce: nonce, expires: expires),
                                                      using: identity.introductionKey)
    }
}

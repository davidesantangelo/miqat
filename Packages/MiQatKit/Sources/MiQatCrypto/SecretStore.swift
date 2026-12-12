import Foundation
import Security

/// Small key-value store for secrets.
public protocol SecretStore: Sendable {
    func read(_ account: String) throws -> Data?
    func write(_ data: Data, account: String) throws
    func delete(_ account: String) throws
}

public struct KeychainError: Error, Equatable {
    public let status: OSStatus
}

/// Generic-password items in the user's login Keychain, one item per account. Not synced to iCloud.
/// The app wraps it in a `BundledSecretStore`, so it reads the Keychain once per launch.
public struct KeychainSecretStore: SecretStore {
    public let service: String

    public init(service: String) { self.service = service }

    private func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    public func read(_ account: String) throws -> Data? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        return result as? Data
    }

    public func write(_ data: Data, account: String) throws {
        let update = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw KeychainError(status: update) }
        var q = query(account)
        q[kSecValueData as String] = data
        q[kSecAttrSynchronizable as String] = false
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func delete(_ account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

/// Keeps every secret in one item of another store and caches it in memory after the first read.
///
/// macOS asks the user before an app reads a Keychain item that another build of it created, once per item and
/// read. One item read once per launch means at most one prompt, and later reads never block on the Keychain.
/// Secrets saved by older versions, one item each, are moved into the single item the first time it is loaded.
public final class BundledSecretStore: SecretStore, @unchecked Sendable {
    static let bundleAccount = "secrets"
    private let items: SecretStore
    private let legacyAccounts: [String]
    private let lock = NSLock()
    private var cache: [String: Data]?

    public init(items: SecretStore, legacyAccounts: [String] = []) {
        self.items = items
        self.legacyAccounts = legacyAccounts
    }

    public func read(_ account: String) throws -> Data? {
        try lock.withLock { try loaded()[account] }
    }

    public func write(_ data: Data, account: String) throws {
        try lock.withLock {
            var values = try loaded()
            values[account] = data
            try items.write(try Self.encode(values), account: Self.bundleAccount)
            cache = values
        }
    }

    public func delete(_ account: String) throws {
        try lock.withLock {
            var values = try loaded()
            guard values.removeValue(forKey: account) != nil else { return }
            if values.isEmpty {
                try items.delete(Self.bundleAccount)
            } else {
                try items.write(try Self.encode(values), account: Self.bundleAccount)
            }
            cache = values
        }
    }

    /// Call with the lock held.
    private func loaded() throws -> [String: Data] {
        if let cache { return cache }
        var values: [String: Data] = [:]
        if let blob = try items.read(Self.bundleAccount) {
            values = try PropertyListDecoder().decode([String: Data].self, from: blob)
        } else {
            for account in legacyAccounts {
                if let data = try items.read(account) { values[account] = data }
            }
            if !values.isEmpty {
                try items.write(try Self.encode(values), account: Self.bundleAccount)
                for account in legacyAccounts { try? items.delete(account) }
            }
        }
        cache = values
        return values
    }

    private static func encode(_ values: [String: Data]) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(values)
    }
}

/// For tests and previews.
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    private var readCount = 0

    public init() {}

    /// How many times `read` was called, to check caching in tests.
    public var reads: Int { lock.withLock { readCount } }
    /// The accounts stored, to check migrations in tests.
    public var accounts: Set<String> { lock.withLock { Set(items.keys) } }

    public func read(_ account: String) throws -> Data? {
        lock.withLock {
            readCount += 1
            return items[account]
        }
    }

    public func write(_ data: Data, account: String) throws {
        lock.withLock { items[account] = data }
    }

    public func delete(_ account: String) throws {
        _ = lock.withLock { items.removeValue(forKey: account) }
    }
}

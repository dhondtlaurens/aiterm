import Foundation
import Security
import Synchronization

public protocol SecretStore {
    func get(_ key: String) -> String?
    func read(_ key: String) -> SecretRead
    /// The stored value as it is now, past any in-memory copy: for a check that must see a change
    /// made outside this process, such as a saved key's approval.
    func readCurrent(_ key: String) -> SecretRead
    /// `false` when the secret could not be stored, so a caller can say so instead of silently
    /// losing the token.
    @discardableResult func set(_ key: String, _ value: String?) -> Bool
}

public enum SecretRead: Equatable, Sendable {
    case value(String), missing, unavailable
    public var string: String? { if case .value(let value) = self { value } else { nil } }
}

extension SecretStore {
    /// In-memory stores and simple adapters have no read refusal. Keychain adapters override this.
    public func read(_ key: String) -> SecretRead { get(key).map(SecretRead.value) ?? .missing }
    /// Stores without a cache are always current.
    public func readCurrent(_ key: String) -> SecretRead { read(key) }
}

public final class MemorySecretStore: SecretStore, Sendable {
    private let held = Mutex<[String: String]>([:])
    public init() {}
    var values: [String: String] { held.withLock { $0 } }
    public func get(_ key: String) -> String? { held.withLock { $0[key] } }
    @discardableResult public func set(_ key: String, _ value: String?) -> Bool { held.withLock { $0[key] = value }; return true }
}

/// What reading one Keychain item came to. `refused` is not `missing`: the person denied access,
/// or the item could not be read, and writing over it would throw away what it holds.
enum KeychainRead: Equatable {
    case found(Data)
    case missing
    case refused
}

/// The Keychain's generic-password items under one service, one per account. A stand-in replaces
/// it in tests, which never touch the real Keychain.
protocol KeychainItems: Sendable {
    func read(_ account: String) -> KeychainRead
    func write(_ account: String, _ data: Data) -> Bool
    func delete(_ account: String) -> Bool
}

struct SystemKeychainItems: KeychainItems {
    let service: String
    var allowsInteraction = true
    private func query(_ account: String) -> [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account] }

    func read(_ account: String) -> KeychainRead {
        var q = query(account); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        if !allowsInteraction { q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail }
        var out: CFTypeRef?
        switch SecItemCopyMatching(q as CFDictionary, &out) {
        case errSecSuccess: return (out as? Data).map(KeychainRead.found) ?? .refused
        case errSecItemNotFound: return .missing
        default: return .refused
        }
    }

    /// Updates in place when the item exists and adds it otherwise, rather than deleting first: a
    /// delete that succeeds followed by an add that fails would throw the secret away.
    func write(_ account: String, _ data: Data) -> Bool {
        let update = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return true }
        guard update == errSecItemNotFound else { return false }
        var q = query(account); q[kSecValueData as String] = data
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    func delete(_ account: String) -> Bool {
        let status = SecItemDelete(query(account) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

/// Every AiTerm secret, kept as one JSON object in one Keychain item. macOS asks for access per
/// item, so all secrets share one access prompt. The item is read once per
/// process and kept: `shared` is the one the app uses, so every reader after the first, on any
/// thread, is answered from memory, and readers that arrive together wait for that first read
/// instead of each asking.
public final class Keychain: SecretStore, Sendable {
    public static let shared = Keychain()
    static let account = "secrets"
    private let items: any KeychainItems
    /// `nil` until the item has been read. A refused read leaves it `nil`, so a later call asks again.
    private let secrets = Mutex<[String: String]?>(nil)

    public convenience init(service: String = "com.laurensdhondt.aiterm") { self.init(items: SystemKeychainItems(service: service)) }
    init(items: any KeychainItems) { self.items = items }

    public func get(_ key: String) -> String? {
        read(key).string
    }

    public func read(_ key: String) -> SecretRead {
        secrets.withLock { cached in
            guard let values = load(&cached) else { return .unavailable }
            return values[key].map(SecretRead.value) ?? .missing
        }
    }

    /// Reads the item again and keeps what it holds now. A refused read reports `unavailable` and
    /// leaves the earlier copy as it was.
    public func readCurrent(_ key: String) -> SecretRead {
        secrets.withLock { cached in
            var fresh: [String: String]?
            guard let values = load(&fresh) else { return .unavailable }
            cached = values
            return values[key].map(SecretRead.value) ?? .missing
        }
    }

    @discardableResult
    public func set(_ key: String, _ value: String?) -> Bool {
        secrets.withLock { cached in
            guard var next = load(&cached) else { return false }
            next[key] = value
            guard store(next) else { return false }
            cached = next
            return true
        }
    }

    private func load(_ cached: inout [String: String]?) -> [String: String]? {
        if let cached { return cached }
        switch items.read(Self.account) {
        case .found(let data):
            cached = try? JSONDecoder().decode([String: String].self, from: data)
        case .missing:
            cached = [:]
        case .refused:
            break
        }
        return cached
    }

    /// No secrets left is no item at all.
    private func store(_ secrets: [String: String]) -> Bool {
        if secrets.isEmpty { return items.delete(Self.account) }
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(secrets) else { return false }
        return items.write(Self.account, data)
    }
}

/// Worker guard subprocesses read only. They cannot prompt, save or delete.
public struct ReadOnlyKeychain: SecretStore, Sendable {
    private let items: any KeychainItems
    public init(service: String = "com.laurensdhondt.aiterm") {
        items = SystemKeychainItems(service: service, allowsInteraction: false)
    }
    init(items: any KeychainItems) { self.items = items }
    public func get(_ key: String) -> String? {
        read(key).string
    }
    public func read(_ key: String) -> SecretRead {
        switch items.read(Keychain.account) {
        case .found(let bytes):
            guard let values = try? JSONDecoder().decode([String: String].self, from: bytes) else { return .unavailable }
            return values[key].map(SecretRead.value) ?? .missing
        case .missing: return .missing
        case .refused: return .unavailable
        }
    }
    @discardableResult public func set(_ key: String, _ value: String?) -> Bool { false }
}

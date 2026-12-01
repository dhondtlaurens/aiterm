import CryptoKit
import Foundation

/// The origin authorized with a credential, using the transport's DNS and default-port rules.
public struct CredentialOrigin: Codable, Equatable, Sendable, CustomStringConvertible {
    public let scheme: String
    public let host: String
    public let port: Int
    private let baseURL: URL

    public init?(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.comparableHost, !host.isEmpty else { return nil }
        let port = url.comparablePort ?? (scheme == "https" ? 443 : 80)
        guard let baseURL = Self.baseURL(scheme: scheme, host: host, port: port) else { return nil }
        self.scheme = scheme; self.host = host; self.port = port
        self.baseURL = baseURL
    }

    private static func baseURL(scheme: String, host: String, port: Int) -> URL? {
        guard ["http", "https"].contains(scheme), !host.isEmpty, (1...65535).contains(port) else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        // URL.host omits IPv6 brackets; URLComponents needs them to rebuild the authority.
        components.host = host.contains(":") ? "[\(host)]" : host
        if port != (scheme == "https" ? 443 : 80) { components.port = port }
        return components.url
    }

    public var description: String { baseURL.absoluteString }
    public func matches(_ url: URL) -> Bool {
        CredentialOrigin(url) != nil && url.isSameOrigin(as: baseURL)
    }

    private enum CodingKeys: String, CodingKey { case scheme, host, port }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let scheme = try values.decode(String.self, forKey: .scheme)
        let host = try values.decode(String.self, forKey: .host)
        let port = try values.decode(Int.self, forKey: .port)
        guard let url = Self.baseURL(scheme: scheme, host: host, port: port), let origin = CredentialOrigin(url),
              origin.scheme == scheme, origin.host == host, origin.port == port else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid credential origin"))
        }
        self = origin
    }
}

/// One opaque SecretStore value: preferences cannot replace the approval stored with the token.
struct IntegrationCredential: Codable {
    let version: Int
    let origin: CredentialOrigin
    let token: String

    static func encoded(token: String, url: URL) -> String? {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, let origin = CredentialOrigin(url) else { return nil }
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        guard let bytes = try? encoder.encode(Self(version: 1, origin: origin, token: token)) else { return nil }
        return String(data: bytes, encoding: .utf8)
    }

    static func decode(_ raw: String) -> IntegrationCredential? {
        guard let record = try? JSONDecoder().decode(Self.self, from: Data(raw.utf8)),
              record.version == 1, !record.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return record
    }

    /// The token of a value saved before origins were bound: not a record, not record-shaped, not blank.
    static func legacyToken(_ raw: String) -> String? {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard decode(raw) == nil, !token.isEmpty, !token.hasPrefix("{") else { return nil }
        return token
    }
}

/// Identifies the exact stored bytes of a token-only value without carrying the token.
public struct SavedKeyFingerprint: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let digest: Data

    public init(_ raw: String) { digest = Data(SHA256.hash(data: Data(raw.utf8))) }

    public var description: String { "SavedKeyFingerprint(redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// A token-only key the person confirmed for one displayed origin. Its description never includes the token.
public struct ApprovedSavedKey: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let origin: CredentialOrigin
    public let fingerprint: SavedKeyFingerprint
    public let token: String

    /// Confirmation succeeds only while the store still holds the exact token-only bytes the card was opened with.
    public static func approve(_ read: SecretRead, fingerprint: SavedKeyFingerprint, origin: CredentialOrigin) -> SavedKeyCheck {
        switch read {
        case .unavailable: return .unavailable
        case .missing: return .changed
        case .value(let raw):
            guard SavedKeyFingerprint(raw) == fingerprint, let token = IntegrationCredential.legacyToken(raw) else { return .changed }
            return .current(Self(origin: origin, fingerprint: fingerprint, token: token))
        }
    }

    /// Before use: the same legacy bytes, or the protected record a Save of this approval wrote.
    public func check(_ read: SecretRead) -> SavedKeyCheck {
        switch read {
        case .unavailable: .unavailable
        case .missing: .changed
        case .value(let raw): isHeld(by: raw) ? .current(self) : .changed
        }
    }

    func isHeld(by raw: String?) -> Bool {
        guard let raw else { return false }
        if let record = IntegrationCredential.decode(raw) {
            return record.origin == origin && record.token.trimmingCharacters(in: .whitespacesAndNewlines) == token
        }
        return SavedKeyFingerprint(raw) == fingerprint && IntegrationCredential.legacyToken(raw) == token
    }

    public var description: String { "ApprovedSavedKey(origin: \(origin), token: redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["origin": origin], displayStyle: .struct) }
}

public enum SavedKeyCheck: Equatable, Sendable {
    case current(ApprovedSavedKey), changed, unavailable
}

public enum IntegrationCredentialState: Equatable, Sendable {
    case missing, invalid, unavailable, ready
    /// A token-only value saved before origins were bound; reusable only after confirmation.
    case legacy(SavedKeyFingerprint)
    case mismatched(CredentialOrigin)
}

/// Prepared off the main actor. Unusable credentials carry display metadata, never a token.
public struct IntegrationSetup<Config: Equatable & Sendable>: Equatable, Sendable {
    public let config: Config?
    public let address: String?
    public let email: String?
    public let hasSavedSetup: Bool
    public let state: IntegrationCredentialState

    public init(config: Config? = nil, address: String? = nil, email: String? = nil,
                hasSavedSetup: Bool = false, state: IntegrationCredentialState = .missing) {
        self.config = config; self.address = address; self.email = email
        self.hasSavedSetup = hasSavedSetup || config != nil; self.state = state
    }

    static func read(key: String, address: String?, email: String? = nil, store: any SecretStore,
                     make: (URL, String) -> Config?) -> Self {
        let read = store.read(key)
        let saved = address != nil || email != nil || read != .missing
        func result(_ state: IntegrationCredentialState, config: Config? = nil) -> Self {
            Self(config: config, address: address, email: email, hasSavedSetup: saved, state: state)
        }
        switch read {
        case .unavailable: return result(.unavailable)
        case .missing: return result(.missing)
        case .value(let raw):
            guard let record = IntegrationCredential.decode(raw) else {
                return result(IntegrationCredential.legacyToken(raw) == nil ? .invalid : .legacy(SavedKeyFingerprint(raw)))
            }
            guard let address, let url = URL(string: address), CredentialOrigin(url) != nil else { return result(.invalid) }
            guard record.origin.matches(url) else { return result(.mismatched(record.origin)) }
            guard let config = make(url, record.token.trimmingCharacters(in: .whitespacesAndNewlines)) else { return result(.invalid) }
            return result(.ready, config: config)
        }
    }
}

public struct IntegrationSettingsState: Equatable, Sendable {
    public var jira: IntegrationSetup<JiraConfig>
    public var gitLab: IntegrationSetup<GitLabConfig>
    public static let empty = Self()

    public init(jira: IntegrationSetup<JiraConfig> = .init(), gitLab: IntegrationSetup<GitLabConfig> = .init()) {
        self.jira = jira; self.gitLab = gitLab
    }

    public static func load(store: any SecretStore = Keychain.shared, defaults: UserDefaults = .standard) -> Self {
        Self(jira: JiraSettings.loadForSettings(store: store, defaults: defaults),
             gitLab: GitLabSettings.loadForSettings(store: store, defaults: defaults))
    }
}

/// Raw persisted state for undo. An unavailable read cannot be mistaken for a missing secret.
public struct IntegrationSettingsSnapshot {
    private let key: String
    private let secret: String?
    private let preferences: [String: Any]
    private let preferenceKeys: [String]

    /// `current` reads past the Keychain's in-memory copy, for a Save that must see outside changes.
    init?(key: String, preferenceKeys: [String], store: any SecretStore, defaults: UserDefaults, current: Bool = false) {
        switch current ? store.readCurrent(key) : store.read(key) {
        case .unavailable: return nil
        case .missing: secret = nil
        case .value(let value): secret = value
        }
        self.key = key; self.preferenceKeys = preferenceKeys
        preferences = preferenceKeys.reduce(into: [:]) { $0[$1] = defaults.object(forKey: $1) }
    }

    /// Save rechecks a confirmed key against the very read its undo will restore.
    public func holds(_ key: ApprovedSavedKey) -> Bool { key.isHeld(by: secret) }

    public func restore(store: any SecretStore, defaults: UserDefaults) -> Bool {
        guard store.set(key, secret) else { return false }
        for preference in preferenceKeys { defaults.set(preferences[preference], forKey: preference) }
        return true
    }
}

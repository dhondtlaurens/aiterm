import Foundation

public enum GitLabSettings {
    public static func load(store: any SecretStore = Keychain.shared, defaults: UserDefaults = .standard) -> GitLabConfig? {
        loadForSettings(store: store, defaults: defaults).config
    }

    /// Reading is inert: an unbound or mismatched secret supplies no configured client.
    public static func loadForSettings(store: any SecretStore = Keychain.shared, defaults: UserDefaults = .standard) -> IntegrationSetup<GitLabConfig> {

        return IntegrationSetup.read(key: "gitlab.token", address: defaults.string(forKey: "gitlab.host"), store: store) { url, token in
            GitLabConfig(hostURL: url, token: token)
        }
    }

    /// Approval and token are one protected write. Preferences change only after it succeeds.
    @discardableResult
    public static func save(_ cfg: GitLabConfig?, store: any SecretStore = Keychain.shared, defaults: UserDefaults = .standard) -> Bool {
        let raw: String?
        if let cfg {
            guard let record = IntegrationCredential.encoded(token: cfg.token, url: cfg.hostURL) else { return false }
            raw = record
        } else { raw = nil }
        guard store.set("gitlab.token", raw) else { return false }
        defaults.set(cfg?.hostURL.absoluteString, forKey: "gitlab.host")
        HostUserMemo.invalidate(.gitLab)
        return true
    }

    public static func snapshot(store: any SecretStore, defaults: UserDefaults, current: Bool = false) -> IntegrationSettingsSnapshot? {
        IntegrationSettingsSnapshot(key: "gitlab.token", preferenceKeys: ["gitlab.host"], store: store, defaults: defaults, current: current)
    }

    @discardableResult
    public static func restore(_ snapshot: IntegrationSettingsSnapshot, store: any SecretStore, defaults: UserDefaults) -> Bool {
        guard snapshot.restore(store: store, defaults: defaults) else { return false }
        HostUserMemo.invalidate(.gitLab)
        return true
    }
}

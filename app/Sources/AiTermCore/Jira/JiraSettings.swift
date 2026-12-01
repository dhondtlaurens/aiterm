import Foundation

public enum JiraSettings {
    public static func load(store: any SecretStore = Keychain.shared, defaults: UserDefaults = .standard) -> JiraConfig? {
        loadForSettings(store: store, defaults: defaults).config
    }

    /// Reading is inert: an unbound or mismatched secret supplies no configured client.
    public static func loadForSettings(store: any SecretStore = Keychain.shared, defaults: UserDefaults = .standard) -> IntegrationSetup<JiraConfig> {
        let email = defaults.string(forKey: "jira.email")?.trimmingCharacters(in: .whitespacesAndNewlines)
        return IntegrationSetup.read(key: "jira.token", address: defaults.string(forKey: "jira.site"), email: email, store: store) { url, token in
            guard let email, !email.isEmpty else { return nil }
            return JiraConfig(siteURL: url, email: email, token: token)
        }
    }

    /// Approval and token are one protected write. Preferences change only after it succeeds.
    @discardableResult
    public static func save(_ cfg: JiraConfig?, store: any SecretStore = Keychain.shared, defaults: UserDefaults = .standard) -> Bool {
        let raw: String?
        if let cfg {
            guard !cfg.email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            guard let record = IntegrationCredential.encoded(token: cfg.token, url: cfg.siteURL) else { return false }
            raw = record
        } else { raw = nil }
        guard store.set("jira.token", raw) else { return false }
        defaults.set(cfg?.siteURL.absoluteString, forKey: "jira.site")
        defaults.set(cfg?.email.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "jira.email")
        return true
    }

    public static func snapshot(store: any SecretStore, defaults: UserDefaults, current: Bool = false) -> IntegrationSettingsSnapshot? {
        IntegrationSettingsSnapshot(key: "jira.token", preferenceKeys: ["jira.site", "jira.email"], store: store, defaults: defaults, current: current)
    }

    @discardableResult
    public static func restore(_ snapshot: IntegrationSettingsSnapshot, store: any SecretStore, defaults: UserDefaults) -> Bool {
        guard snapshot.restore(store: store, defaults: defaults) else { return false }
        return true
    }
}

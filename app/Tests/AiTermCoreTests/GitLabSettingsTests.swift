import Testing
import Foundation
@testable import AiTermCore
@testable import AiTermTestSupport

@Suite struct GitLabSettingsTests {
    @Test(arguments: ["https://gitlab-b.invalid", "http://gitlab-a.invalid", "https://gitlab-a.invalid:8443"])
    func preferencesCannotRetargetASavedSecret(destination: String) async throws {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        let original = GitLabConfig(hostURL: URL(string: "https://gitlab-a.invalid")!, token: "synthetic-gitlab-a")
        let stub = StubSession { _ in (200, Data(#"{"username":"synthetic-person"}"#.utf8)) }
        #expect(GitLabSettings.save(original, store: store, defaults: defaults))
        let first = try #require(GitLabSettings.load(store: store, defaults: defaults))
        _ = try await GitLabClient.testConnection(config: first, session: stub.session)
        defaults.set(destination, forKey: "gitlab.host")
        let changed = GitLabSettings.load(store: store, defaults: defaults)
        #expect(changed == nil)
        if let changed { _ = try await GitLabClient.testConnection(config: changed, session: stub.session) }
        defaults.set(original.hostURL.absoluteString, forKey: "gitlab.host")
        let restored = try #require(GitLabSettings.load(store: store, defaults: defaults))
        _ = try await GitLabClient.testConnection(config: restored, session: stub.session)
        #expect(stub.requests.count == 2)
        #expect(stub.requests.allSatisfy { $0.url?.host == "gitlab-a.invalid" && $0.url?.scheme == "https" && $0.url?.port == nil })
        #expect(stub.requests.first?.value(forHTTPHeaderField: "PRIVATE-TOKEN") == "synthetic-gitlab-a")
        #expect(stub.requests.last?.value(forHTTPHeaderField: "PRIVATE-TOKEN") == "synthetic-gitlab-a")
    }

    @Test func aLegacyTokenLoadsAsAFingerprintForSettingsAndNothingForClients() {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        defaults.set("https://a.invalid", forKey: "gitlab.host")
        store.set("gitlab.token", "synthetic-legacy")
        let setup = GitLabSettings.loadForSettings(store: store, defaults: defaults)
        #expect(setup.state == .legacy(SavedKeyFingerprint("synthetic-legacy")))
        #expect(setup.config == nil && setup.hasSavedSetup)
        #expect(GitLabSettings.load(store: store, defaults: defaults) == nil)
        #expect(store.get("gitlab.token") == "synthetic-legacy", "reading is inert")
    }

    @Test func credentialsAreTrimmedWhenSavedAndLoaded() {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        let config = GitLabConfig(hostURL: URL(string: "https://stub.invalid")!, token: "  secret\n")
        #expect(GitLabSettings.save(config, store: store, defaults: defaults))
        #expect(IntegrationCredential.decode(store.get("gitlab.token") ?? "")?.token == "secret")
        #expect(GitLabSettings.load(store: store, defaults: defaults)?.token == "secret")
        store.set("gitlab.token", "  legacy\n")
        #expect(GitLabSettings.load(store: store, defaults: defaults) == nil)
        store.set("gitlab.token", " \n")
        #expect(GitLabSettings.load(store: store, defaults: defaults) == nil)
    }

    @Test func testSaveAndLoadSplitSecretFromDefaults() {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        #expect(GitLabSettings.load(store: store, defaults: defaults) == nil)
        let cfg = GitLabConfig(hostURL: URL(string: "https://git.example.net")!, token: "secret")
        #expect(GitLabSettings.save(cfg, store: store, defaults: defaults))
        #expect(GitLabSettings.load(store: store, defaults: defaults) == cfg)
        #expect(defaults.string(forKey: "gitlab.host") == "https://git.example.net")
        #expect(defaults.string(forKey: "gitlab.token") == nil)
        #expect(IntegrationCredential.decode(store.get("gitlab.token") ?? "")?.token == "secret")
        GitLabSettings.save(nil, store: store, defaults: defaults)
        #expect(GitLabSettings.load(store: store, defaults: defaults) == nil)
        #expect(store.get("gitlab.token") == nil)
    }

    /// The token goes in first, so a refused Keychain write never leaves a host behind that
    /// describes credentials which are not there.
    @Test func testRefusedSecretWriteLeavesTheHostAlone() {
        let store = RefusingSecretStore(), defaults = ScratchDefaults.make()
        let cfg = GitLabConfig(hostURL: URL(string: "https://git.example.net")!, token: "secret")
        #expect(!GitLabSettings.save(cfg, store: store, defaults: defaults))
        #expect(defaults.string(forKey: "gitlab.host") == nil)
    }
}

private final class RefusingSecretStore: SecretStore {
    func get(_ key: String) -> String? { nil }
    func set(_ key: String, _ value: String?) -> Bool { false }
}

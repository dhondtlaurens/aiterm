import Testing
import Foundation
@testable import AiTermCore
@testable import AiTermTestSupport

@Suite struct JiraSettingsTests {
    @Test(arguments: ["https://jira-b.invalid", "http://jira-a.invalid", "https://jira-a.invalid:8443"])
    func preferencesCannotRetargetASavedSecret(destination: String) async throws {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        let original = JiraConfig(siteURL: URL(string: "https://jira-a.invalid")!, email: "person@example.invalid", token: "synthetic-jira-a")
        let stub = StubSession { _ in (200, Data(#"{"displayName":"Synthetic Person"}"#.utf8)) }
        #expect(JiraSettings.save(original, store: store, defaults: defaults))
        let first = try #require(JiraSettings.load(store: store, defaults: defaults))
        _ = try await JiraClient(config: first, session: stub.session).testConnection()
        defaults.set(destination, forKey: "jira.site")
        let changed = JiraSettings.load(store: store, defaults: defaults)
        #expect(changed == nil)
        if let changed { _ = try await JiraClient(config: changed, session: stub.session).testConnection() }
        defaults.set(original.siteURL.absoluteString, forKey: "jira.site")
        let restored = try #require(JiraSettings.load(store: store, defaults: defaults))
        _ = try await JiraClient(config: restored, session: stub.session).testConnection()
        #expect(stub.requests.count == 2)
        #expect(stub.requests.allSatisfy { $0.url?.host == "jira-a.invalid" && $0.url?.scheme == "https" && $0.url?.port == nil })
        let authorization = "Basic " + Data("person@example.invalid:synthetic-jira-a".utf8).base64EncodedString()
        #expect(stub.requests.first?.value(forHTTPHeaderField: "Authorization") == authorization)
        #expect(stub.requests.last?.value(forHTTPHeaderField: "Authorization") == authorization)
    }

    @Test func aLegacyTokenLoadsAsAFingerprintForSettingsAndNothingForClients() {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        defaults.set("https://a.invalid", forKey: "jira.site")
        defaults.set("person@example.invalid", forKey: "jira.email")
        store.set("jira.token", "synthetic-legacy")
        let setup = JiraSettings.loadForSettings(store: store, defaults: defaults)
        #expect(setup.state == .legacy(SavedKeyFingerprint("synthetic-legacy")))
        #expect(setup.config == nil && setup.hasSavedSetup)
        #expect(JiraSettings.load(store: store, defaults: defaults) == nil)
        #expect(store.get("jira.token") == "synthetic-legacy", "reading is inert")
    }

    @Test func credentialsAreTrimmedWhenSavedAndLoaded() {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        let config = JiraConfig(siteURL: URL(string: "https://stub.invalid")!, email: "  me@example.invalid\n", token: "  secret\n")
        #expect(JiraSettings.save(config, store: store, defaults: defaults))
        #expect(IntegrationCredential.decode(store.get("jira.token") ?? "")?.token == "secret")
        #expect(JiraSettings.load(store: store, defaults: defaults)?.token == "secret")
        store.set("jira.token", "  legacy\n")
        #expect(JiraSettings.load(store: store, defaults: defaults) == nil)
        store.set("jira.token", " \n")
        #expect(JiraSettings.load(store: store, defaults: defaults) == nil)
        #expect(defaults.string(forKey: "jira.email") == "me@example.invalid")
    }

    @Test func testSaveAndLoadSplitSecretFromDefaults() {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        #expect(JiraSettings.load(store: store, defaults: defaults) == nil)
        let cfg = JiraConfig(siteURL: URL(string: "http://alice:password@x.atlassian.net:80/")!,
                             email: "me@x.com", token: "secret")
        JiraSettings.save(cfg, store: store, defaults: defaults)
        #expect(JiraSettings.load(store: store, defaults: defaults) == cfg)
        #expect(defaults.string(forKey: "jira.site") == "http://x.atlassian.net")
        #expect(defaults.string(forKey: "jira.token") == nil)
        #expect(IntegrationCredential.decode(store.get("jira.token") ?? "")?.token == "secret")
        JiraSettings.save(nil, store: store, defaults: defaults)
        #expect(JiraSettings.load(store: store, defaults: defaults) == nil)
        #expect(store.get("jira.token") == nil)
    }
}

import Testing
import Foundation
import Synchronization
@testable import AiTermCore
@testable import AiTermTestSupport

/// Every secret lives in one Keychain item, read once per process, so macOS asks for access once
/// rather than once per token. The items are a stand-in: a test never touches the real Keychain.
@Suite struct KeychainTests {
    @Test func unavailableReadsAreNotMissingSnapshots() {
        let items = FakeKeychainItems([Keychain.account: #"{"jira.token":"synthetic-legacy"}"#], refusesReads: true)
        let defaults = ScratchDefaults.make(), keychain = Keychain(items: items)
        #expect(keychain.read("jira.token") == .unavailable)
        #expect(ReadOnlyKeychain(items: items).read("jira.token") == .unavailable)
        #expect(JiraSettings.snapshot(store: keychain, defaults: defaults) == nil)
        items.refusesReads.withLock { $0 = false }
        #expect(keychain.read("jira.token") == .value("synthetic-legacy"))
        #expect(keychain.read("gitlab.token") == .missing)
    }

    /// The app's Keychain answers reads from memory after the first, so a saved key's approval is
    /// checked against the item as it is now: a change or deletion outside the app counts.
    @Test func savedKeyChecksReadPastTheInMemoryCopy() {
        let items = FakeKeychainItems([Keychain.account: #"{"jira.token":"synthetic-legacy"}"#])
        let keychain = Keychain(items: items), defaults = ScratchDefaults.make()
        let origin = CredentialOrigin(URL(string: "https://jira-a.invalid")!)!
        guard case .current(let key) = ApprovedSavedKey.approve(keychain.read("jira.token"),
                                                                fingerprint: SavedKeyFingerprint("synthetic-legacy"), origin: origin) else {
            Issue.record("the saved bytes approve"); return
        }
        items.values.withLock { $0[Keychain.account] = Data(#"{"jira.token":"synthetic-rotated"}"#.utf8) }
        #expect(keychain.read("jira.token") == .value("synthetic-legacy"), "the in-memory copy is stale")
        #expect(JiraSettings.snapshot(store: keychain, defaults: defaults)?.holds(key) == true)
        #expect(JiraSettings.snapshot(store: keychain, defaults: defaults, current: true)?.holds(key) == false)
        #expect(key.check(keychain.readCurrent("jira.token")) == .changed)
        #expect(keychain.read("jira.token") == .value("synthetic-rotated"), "a current read replaces the copy")
        items.values.withLock { $0[Keychain.account] = nil }
        #expect(keychain.readCurrent("jira.token") == .missing)
        items.values.withLock { $0[Keychain.account] = Data(#"{"jira.token":"synthetic-later"}"#.utf8) }
        items.refusesReads.withLock { $0 = true }
        #expect(keychain.readCurrent("jira.token") == .unavailable)
        #expect(keychain.read("jira.token") == .missing, "a refused current read keeps the earlier copy")
    }

    @Test func readOnlyWorkersEnforceProtectedOriginApproval() {
        let items = FakeKeychainItems(), defaults = ScratchDefaults.make()
        let config = GitLabConfig(hostURL: URL(string: "https://gitlab-a.invalid")!, token: "synthetic-gitlab-a")
        #expect(GitLabSettings.save(config, store: Keychain(items: items), defaults: defaults))
        let reader = ReadOnlyKeychain(items: items)
        #expect(GitLabSettings.load(store: reader, defaults: defaults) == config)
        defaults.set("https://gitlab-b.invalid", forKey: "gitlab.host")
        #expect(GitLabSettings.load(store: reader, defaults: defaults) == nil)
        defaults.set(config.hostURL.absoluteString, forKey: "gitlab.host")
        #expect(GitLabSettings.load(store: reader, defaults: defaults) == config)
        #expect(!reader.set("gitlab.token", nil))
    }

    @Test func corruptKeychainDataCannotBecomeAnEmptyRollbackSnapshot() {
        let items = FakeKeychainItems([Keychain.account: "not JSON"])
        #expect(Keychain(items: items).read("jira.token") == .unavailable)
        #expect(ReadOnlyKeychain(items: items).read("jira.token") == .unavailable)
        #expect(!Keychain(items: items).set("jira.token", "replacement"))
    }

    @Test func aWorkerGuardReadsSecretsWithoutWrites() {
        let items = FakeKeychainItems([Keychain.account: #"{"gitlab.token":"g"}"#])
        let store = ReadOnlyKeychain(items: items)
        #expect(store.get("gitlab.token") == "g")
        #expect(!store.set("gitlab.token", "other"))
        #expect(items.accounts == [Keychain.account])
        #expect(SystemKeychainItems(service: "synthetic", allowsInteraction: false).allowsInteraction == false)
    }

    @Test func everySecretLivesInOneItem() {
        let items = FakeKeychainItems()
        let keychain = Keychain(items: items)
        #expect(keychain.set("jira.token", "j"))
        #expect(keychain.set("gitlab.token", "g"))
        #expect(keychain.set("github.token", "h"))
        #expect(items.accounts == [Keychain.account])
        #expect(Keychain(items: items).get("gitlab.token") == "g")
    }

    @Test func theItemIsReadOncePerProcess() {
        let items = FakeKeychainItems()
        Keychain(items: items).set("jira.token", "j")
        let keychain = Keychain(items: items)
        items.reads.withLock { $0 = 0 }
        #expect(keychain.get("jira.token") == "j")
        #expect(keychain.get("gitlab.token") == nil)
        keychain.set("github.token", "h")
        #expect(keychain.get("github.token") == "h")
        #expect(items.reads.withLock { $0 } == 1)
    }

    /// A read the person denied is not an empty Keychain: writing then would replace every other
    /// secret with the one being saved.
    @Test func aRefusedReadIsNeverWrittenOver() {
        let items = FakeKeychainItems([Keychain.account: #"{"jira.token":"j"}"#], refusesReads: true)
        let keychain = Keychain(items: items)
        #expect(keychain.get("jira.token") == nil)
        #expect(!keychain.set("gitlab.token", "g"))
        items.refusesReads.withLock { $0 = false }
        #expect(Keychain(items: items).get("jira.token") == "j")
        #expect(Keychain(items: items).get("gitlab.token") == nil)
    }

    @Test func aRefusedWriteKeepsWhatWasThere() {
        let items = FakeKeychainItems()
        let keychain = Keychain(items: items)
        keychain.set("jira.token", "j")
        items.refusesWrites.withLock { $0 = true }
        #expect(!keychain.set("jira.token", "other"))
        #expect(keychain.get("jira.token") == "j")
    }

    @Test func removingTheLastSecretRemovesTheItem() {
        let items = FakeKeychainItems()
        let keychain = Keychain(items: items)
        keychain.set("jira.token", "j")
        #expect(keychain.set("jira.token", nil))
        #expect(keychain.get("jira.token") == nil)
        #expect(items.accounts.isEmpty)
    }
}

private final class FakeKeychainItems: KeychainItems {
    let values: Mutex<[String: Data]>
    let reads = Mutex(0)
    let refusesReads: Mutex<Bool>
    let refusesWrites: Mutex<Bool>

    init(_ values: [String: String] = [:], refusesReads: Bool = false, refusesWrites: Bool = false) {
        self.values = Mutex(values.mapValues { Data($0.utf8) })
        self.refusesReads = Mutex(refusesReads)
        self.refusesWrites = Mutex(refusesWrites)
    }

    var accounts: [String] { values.withLock { $0.keys.sorted() } }

    func read(_ account: String) -> KeychainRead {
        reads.withLock { $0 += 1 }
        if refusesReads.withLock({ $0 }) { return .refused }
        return values.withLock { $0[account] }.map(KeychainRead.found) ?? .missing
    }

    func write(_ account: String, _ data: Data) -> Bool {
        if refusesWrites.withLock({ $0 }) { return false }
        values.withLock { $0[account] = data }
        return true
    }

    func delete(_ account: String) -> Bool {
        if refusesWrites.withLock({ $0 }) { return false }
        values.withLock { $0[account] = nil }
        return true
    }
}

import Foundation
import Synchronization
import Testing
import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// The Integrations tab's logic, off the view: what Save stores and refuses, and when each card's
/// connection is tested. Keychain writes go to a `MemorySecretStore`; the testers are stand-ins.
@MainActor
@Suite(.serialized) struct IntegrationSettingsModelTests {
    @Test func changingAnOriginRequiresCredentialEntryBeforeSave() {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        JiraSettings.save(Self.jira, store: store, defaults: defaults)
        GitLabSettings.save(Self.gitLab, store: store, defaults: defaults)
        let m = model(jira: Self.jira, gitLab: Self.gitLab, store: store, defaults: defaults, retestDelay: .seconds(60))
        m.jira.fields.site = "https://jira-b.invalid"
        m.gitLab.fields.host = "https://gitlab-b.invalid"
        #expect(m.jira.fields.token.isEmpty)
        #expect(m.gitLab.fields.token.isEmpty)
        #expect(m.save() != nil)
        #expect(JiraSettings.load(store: store, defaults: defaults) == Self.jira)
        #expect(GitLabSettings.load(store: store, defaults: defaults) == Self.gitLab)
    }

    @Test func savingUnchangedCredentialsWritesNoSecrets() {
        let store = CountingSecretStore(wrapping: MemorySecretStore(), allowing: 0)
        let settings = model(jira: Self.jira, gitLab: Self.gitLab, gitHub: Self.gitHub, store: store)
        #expect(settings.save() == nil)
        #expect(store.writes == 0)
    }

    /// Save is one step: an edit made while it runs lands after it, never between its writes and what it
    /// notes, so the token Save stored is the one it says is saved and the edit stays on the card.
    @Test func anEditMadeWhileSaveRunsLandsAfterIt() async {
        let store = MemorySecretStore()
        let m = model(store: store)
        m.gitHub.fields = GitHubFields(GitHubConfig(token: "token-a"))
        var order: [String] = []
        let edit = Task { @MainActor in
            m.gitHub.fields = GitHubFields(GitHubConfig(token: "token-b"))
            order.append("edit")
        }
        let failure = m.save()
        order.append("saved")
        await edit.value

        #expect(failure == nil)
        #expect(order == ["saved", "edit"], "the edit lands after Save")
        #expect(GitHubSettings.load(store: store) == GitHubConfig(token: "token-a"))
        #expect(m.gitHub.fields == GitHubFields(GitHubConfig(token: "token-b")), "and stays on the card")
    }

    /// A connection test of the new credentials that answers while Save runs lands after it: by then the
    /// credentials it tested are the saved ones, so its failure is the saved service's last test, which the tab Settings
    /// opens on reads.
    @Test func aTestAnswerArrivingWhileSaveRunsIsTheSavedServicesLastTest() async {
        let record = ServiceTestRecord()
        // Each write takes a moment, as a Keychain can: long enough for the answer to come while Save still writes.
        let m = IntegrationSettingsModel(jira: nil, gitLab: nil, gitHub: GitHubConfig(token: "token-a"), store: SlowSecretStore(),
                                         defaults: ScratchDefaults.make(), record: record, retestDelay: .seconds(60),
                                         testJira: { _ in "Jira Person" }, testGitLab: { _ in "GitLab Person" },
                                         testGitHub: { _ in throw ActionUnavailable("Bad credentials") })
        m.gitHub.fields = GitHubFields(GitHubConfig(token: "token-b"))
        m.gitHub.runTest()
        #expect(m.save() == nil)
        await eventually(describing: "the test's answer") { m.gitHub.test?.failed == true }

        #expect(record.gitHubFailed, "the failed test of the saved token is remembered")
    }


    private static let approvedJira = JiraConfig(siteURL: URL(string: "https://jira-a.invalid")!,
                                                 email: "person@example.invalid", token: "synthetic-jira-a")
    private static let approvedGitLab = GitLabConfig(hostURL: URL(string: "https://gitlab-a.invalid")!, token: "synthetic-gitlab-a")

    private func httpModel(store: SecretStore, defaults: UserDefaults,
                           waitToRetest: @escaping @Sendable (Duration) async throws -> Void = { _ in },
                           beforeTest: @escaping @Sendable () async -> Void = {},
                           afterResponse: @escaping @Sendable (String) async -> Void = { _ in }) -> (IntegrationSettingsModel, StubSession) {
        let stub = StubSession { request in
            request.url?.path == "/api/v4/user"
                ? (200, Data(#"{"username":"synthetic-person"}"#.utf8))
                : (200, Data(#"{"displayName":"Synthetic Person"}"#.utf8))
        }
        let session = stub.session
        let prepared = IntegrationSettingsState.load(store: store, defaults: defaults)
        let m = IntegrationSettingsModel(jira: prepared.jira.config, gitLab: prepared.gitLab.config,
            store: store, defaults: defaults, prepared: prepared, retestDelay: .zero,
            waitToRetest: waitToRetest, beforeTest: beforeTest,
            testJira: {
                let name = try await JiraClient(config: $0, session: session).testConnection()
                await afterResponse("jira")
                return name
            },
            testGitLab: {
                let name = try await GitLabClient.testConnection(config: $0, session: session)
                await afterResponse("gitlab")
                return name
            },
            testGitHub: { _ in "synthetic-github" })
        return (m, stub)
    }

    private func saveApprovedConnections(store: SecretStore, defaults: UserDefaults) {
        #expect(JiraSettings.save(Self.approvedJira, store: store, defaults: defaults))
        #expect(GitLabSettings.save(Self.approvedGitLab, store: store, defaults: defaults))
    }

    @Test(arguments: ["host", "scheme", "port", "invalid"])
    func originEditsSendNoSavedCredentialAndCancelKeepsAWorking(change: String) async {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        saveApprovedConnections(store: store, defaults: defaults)
        let jiraRecord = store.get("jira.token"), gitLabRecord = store.get("gitlab.token")
        let (m, stub) = httpModel(store: store, defaults: defaults)
        m.testConfigured()
        await m.jira.settled(); await m.gitLab.settled()
        #expect(stub.requests.count == 2)
        let jiraDestination: String, gitLabDestination: String
        switch change {
        case "scheme": jiraDestination = "http://jira-a.invalid"; gitLabDestination = "http://gitlab-a.invalid"
        case "port": jiraDestination = "https://jira-a.invalid:8443"; gitLabDestination = "https://gitlab-a.invalid:8443"
        case "invalid": jiraDestination = "/relative"; gitLabDestination = "/relative"
        default: jiraDestination = "https://jira-b.invalid"; gitLabDestination = "https://gitlab-b.invalid"
        }
        m.jira.fields.site = jiraDestination
        m.gitLab.fields.host = gitLabDestination
        #expect(m.jira.fields.token.isEmpty && m.gitLab.fields.token.isEmpty)
        m.testConfigured()
        m.jira.runTest(); m.gitLab.runTest()
        await m.jira.settled(); await m.gitLab.settled()
        #expect(stub.requests.count == 2, "all attempted test work settled without another request")
        #expect(m.save() != nil)
        #expect(store.get("jira.token") == jiraRecord && store.get("gitlab.token") == gitLabRecord)
        // Closing without Save leaves both original connections usable.
        let (reopened, original) = httpModel(store: store, defaults: defaults)
        reopened.testConfigured()
        await reopened.jira.settled(); await reopened.gitLab.settled()
        #expect(original.requests.count == 2)
        let jiraRequest = original.requests.first { $0.url?.host == "jira-a.invalid" }
        let gitLabRequest = original.requests.first { $0.url?.host == "gitlab-a.invalid" }
        let authorization = "Basic " + Data("person@example.invalid:synthetic-jira-a".utf8).base64EncodedString()
        #expect(jiraRequest?.value(forHTTPHeaderField: "Authorization") == authorization)
        #expect(gitLabRequest?.value(forHTTPHeaderField: "PRIVATE-TOKEN") == "synthetic-gitlab-a")
    }

    @Test func credentialsEnteredForBPermitAutomaticTestingAndSavingOnlyThoseCredentials() async {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        saveApprovedConnections(store: store, defaults: defaults)
        let (m, stub) = httpModel(store: store, defaults: defaults)
        m.jira.fields.site = "https://jira-b.invalid"
        m.gitLab.fields.host = "https://gitlab-b.invalid"
        m.jira.fields.token = "synthetic-jira-b"
        m.gitLab.fields.token = "synthetic-gitlab-b"
        await m.jira.settled(); await m.gitLab.settled()
        #expect(stub.requests.count == 2)
        let jiraRequest = stub.requests.first { $0.url?.host == "jira-b.invalid" }
        let gitLabRequest = stub.requests.first { $0.url?.host == "gitlab-b.invalid" }
        let authorization = "Basic " + Data("person@example.invalid:synthetic-jira-b".utf8).base64EncodedString()
        #expect(jiraRequest?.value(forHTTPHeaderField: "Authorization") == authorization)
        #expect(gitLabRequest?.value(forHTTPHeaderField: "PRIVATE-TOKEN") == "synthetic-gitlab-b")
        #expect(m.save() == nil)
        #expect(JiraSettings.load(store: store, defaults: defaults)?.token == "synthetic-jira-b")
        #expect(GitLabSettings.load(store: store, defaults: defaults)?.token == "synthetic-gitlab-b")
        let (reopened, saved) = httpModel(store: store, defaults: defaults)
        reopened.testConfigured()
        await reopened.jira.settled(); await reopened.gitLab.settled()
        #expect(saved.requests.first { $0.url?.host == "jira-b.invalid" }?.value(forHTTPHeaderField: "Authorization") == authorization)
        #expect(saved.requests.first { $0.url?.host == "gitlab-b.invalid" }?.value(forHTTPHeaderField: "PRIVATE-TOKEN") == "synthetic-gitlab-b")
    }

    @Test func preferencesChangedAfterOpeningCannotRetargetTheCachedConfiguration() async {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        saveApprovedConnections(store: store, defaults: defaults)
        let (opened, stub) = httpModel(store: store, defaults: defaults)
        defaults.set("https://jira-b.invalid", forKey: "jira.site")
        defaults.set("https://gitlab-b.invalid", forKey: "gitlab.host")
        opened.testConfigured()
        await opened.jira.settled(); await opened.gitLab.settled()
        #expect(stub.requests.count == 2)
        #expect(stub.requests.allSatisfy { ["jira-a.invalid", "gitlab-a.invalid"].contains($0.url?.host ?? "") })
        #expect(opened.save() == nil)
        #expect(JiraSettings.load(store: store, defaults: defaults) == nil)
        #expect(GitLabSettings.load(store: store, defaults: defaults) == nil)
        defaults.set(Self.approvedJira.siteURL.absoluteString, forKey: "jira.site")
        defaults.set(Self.approvedGitLab.hostURL.absoluteString, forKey: "gitlab.host")
        #expect(JiraSettings.load(store: store, defaults: defaults) == Self.approvedJira)
        #expect(GitLabSettings.load(store: store, defaults: defaults) == Self.approvedGitLab)
    }

    @Test(arguments: ["legacy", "mismatched"])
    func reenteringCredentialsReplacesAnUnusableRecordWithApprovedCredentials(state: String) async {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        saveApprovedConnections(store: store, defaults: defaults)
        if state == "legacy" {
            store.set("jira.token", "synthetic-legacy-jira")
            store.set("gitlab.token", "synthetic-legacy-gitlab")
        } else {
            defaults.set("https://jira-b.invalid", forKey: "jira.site")
            defaults.set("https://gitlab-b.invalid", forKey: "gitlab.host")
        }
        let (m, stub) = httpModel(store: store, defaults: defaults)
        m.jira.fields.token = "synthetic-reentered-jira"
        m.gitLab.fields.token = "synthetic-reentered-gitlab"
        await m.jira.settled(); await m.gitLab.settled()
        let authorization = "Basic " + Data("person@example.invalid:synthetic-reentered-jira".utf8).base64EncodedString()
        #expect(stub.requests.count == 2)
        #expect(stub.requests.first { $0.url?.path != "/api/v4/user" }?.value(forHTTPHeaderField: "Authorization") == authorization)
        #expect(stub.requests.first { $0.url?.path == "/api/v4/user" }?.value(forHTTPHeaderField: "PRIVATE-TOKEN") == "synthetic-reentered-gitlab")
        #expect(m.save() == nil)
        #expect(JiraSettings.load(store: store, defaults: defaults)?.token == "synthetic-reentered-jira")
        #expect(GitLabSettings.load(store: store, defaults: defaults)?.token == "synthetic-reentered-gitlab")
    }

    @Test func sameOriginEditsKeepCredentialsButUnsavedTokensCannotFollowAnotherOrigin() {
        var jira = JiraFields(Self.approvedJira), gitLab = GitLabFields(Self.approvedGitLab)
        jira.site = "https://JIRA-A.invalid.:443/path"
        gitLab.host = "https://GITLAB-A.invalid.:443/path"
        #expect(jira.token == Self.approvedJira.token && gitLab.token == Self.approvedGitLab.token)
        jira.site = "https://jira-b.invalid"
        gitLab.host = "https://gitlab-b.invalid"
        #expect(jira.token.isEmpty && gitLab.token.isEmpty)
        jira.site = Self.approvedJira.siteURL.absoluteString
        gitLab.host = Self.approvedGitLab.hostURL.absoluteString
        #expect(jira.token.isEmpty && gitLab.token.isEmpty, "returning to A does not repopulate credentials")
        jira = JiraFields(nil); gitLab = GitLabFields(nil)
        jira.token = "typed-before-origin"; gitLab.token = "typed-before-origin"
        jira.site = "https://jira-a.invalid"; gitLab.host = "https://gitlab-a.invalid"
        #expect(jira.token.isEmpty && gitLab.token.isEmpty)
    }

    @Test func aQueuedTestRechecksAuthorityBeforeStartingItsClient() async {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        saveApprovedConnections(store: store, defaults: defaults)
        let started = TestLatch(), dispatch = TestLatch()
        let (m, stub) = httpModel(store: store, defaults: defaults, beforeTest: {
            started.signal(); await dispatch.wait()
        })
        let jira = m.jira.runTest(), gitLab = m.gitLab.runTest()
        await started.wait()
        m.jira.fields.site = "https://jira-b.invalid"
        m.gitLab.fields.host = "https://gitlab-b.invalid"
        dispatch.signal()
        await jira?.value; await gitLab?.value
        await m.jira.settled(); await m.gitLab.settled()
        #expect(stub.requests.isEmpty)
        #expect(m.jira.test == nil && m.gitLab.test == nil)
    }

    @Test func anOriginEditCancelsAPendingDebounceBeforeAnyRequest() async {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        saveApprovedConnections(store: store, defaults: defaults)
        let waiting = TestLatch(), release = TestLatch()
        let (m, stub) = httpModel(store: store, defaults: defaults, waitToRetest: { _ in
            waiting.signal(); await release.wait()
        })
        m.jira.fields.token = "another-synthetic-jira-a"
        m.gitLab.fields.token = "another-synthetic-gitlab-a"
        await waiting.wait()
        m.jira.fields.site = "https://jira-b.invalid"
        m.gitLab.fields.host = "https://gitlab-b.invalid"
        release.signal()
        await m.jira.settled(); await m.gitLab.settled()
        #expect(stub.requests.isEmpty)
    }

    @Test func responsesAlreadySentToACannotAuthorizeEditedFields() async {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        saveApprovedConnections(store: store, defaults: defaults)
        let jiraReady = TestLatch(), gitLabReady = TestLatch(), release = TestLatch()
        let (m, stub) = httpModel(store: store, defaults: defaults, afterResponse: { service in
            if service == "jira" { jiraReady.signal() } else { gitLabReady.signal() }
            await release.wait()
        })
        let jira = m.jira.runTest(), gitLab = m.gitLab.runTest()
        await jiraReady.wait(); await gitLabReady.wait()
        m.jira.fields.site = "https://jira-b.invalid"
        m.gitLab.fields.host = "https://gitlab-b.invalid"
        release.signal()
        await jira?.value; await gitLab?.value
        await m.jira.settled(); await m.gitLab.settled()
        #expect(stub.requests.count == 2)
        #expect(m.jira.test == nil && m.gitLab.test == nil)
        #expect(m.save() != nil)
    }

    @Test(arguments: ["legacy", "malformed", "mismatched"])
    func unusableSavedSetupsKeepMetadataAndRemovalWithoutSending(state: String) async {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        saveApprovedConnections(store: store, defaults: defaults)
        if state == "mismatched" {
            defaults.set("https://jira-b.invalid", forKey: "jira.site")
            defaults.set("https://gitlab-b.invalid", forKey: "gitlab.host")
        } else {
            store.set("jira.token", state == "legacy" ? "synthetic-legacy-jira" : "{}")
            store.set("gitlab.token", state == "legacy" ? "synthetic-legacy-gitlab" : "{}")
        }
        let jiraRecord = store.get("jira.token"), gitLabRecord = store.get("gitlab.token")
        let (m, stub) = httpModel(store: store, defaults: defaults)
        #expect(m.jira.fields.site == defaults.string(forKey: "jira.site"))
        #expect(m.jira.fields.email == "person@example.invalid")
        #expect(m.gitLab.fields.host == defaults.string(forKey: "gitlab.host"))
        #expect(m.jira.fields.token.isEmpty && m.gitLab.fields.token.isEmpty)
        #expect(m.jira.canDisconnect && m.gitLab.canDisconnect)
        if state == "mismatched" {
            #expect(m.jira.status.text.contains("https://jira-a.invalid"))
            #expect(m.gitLab.status.text.contains("https://gitlab-a.invalid"))
        }
        m.testConfigured(); m.jira.runTest(); m.gitLab.runTest()
        await m.jira.settled(); await m.gitLab.settled()
        #expect(stub.requests.isEmpty)
        m.gitHub.fields.token = "synthetic-github"
        #expect(m.save() == nil, "untouched unusable cards do not block another card")
        #expect(store.get("jira.token") == jiraRecord && store.get("gitlab.token") == gitLabRecord)
        m.jira.disconnect(); m.gitLab.disconnect()
        #expect(store.get("jira.token") == jiraRecord && store.get("gitlab.token") == gitLabRecord, "Cancel would keep the setup")
        #expect(m.save() == nil)
        #expect(store.get("jira.token") == nil && store.get("gitlab.token") == nil)
        #expect(defaults.string(forKey: "jira.site") == nil && defaults.string(forKey: "gitlab.host") == nil)
        #expect(m.jira.status == SettingsStatus(.idle, "Not set up"))
        #expect(m.gitLab.status == SettingsStatus(.idle, "Not set up"))
        await m.jira.settled(); await m.gitLab.settled()
    }

    @Test(arguments: ["legacy", "mismatched"])
    func rollbackRestoresTheExactUntrustedRecordAndPreferences(state: String) async {
        let memory = MemorySecretStore(), defaults = ScratchDefaults.make()
        saveApprovedConnections(store: memory, defaults: defaults)
        if state == "legacy" {
            memory.set("jira.token", "  synthetic-legacy-jira\n")
            memory.set("gitlab.token", "  synthetic-legacy-gitlab\n")
        } else {
            defaults.set("https://jira-b.invalid", forKey: "jira.site")
            defaults.set("https://gitlab-b.invalid", forKey: "gitlab.host")
        }
        let jiraRecord = memory.get("jira.token"), gitLabRecord = memory.get("gitlab.token")
        let jiraAddress = defaults.string(forKey: "jira.site"), gitLabAddress = defaults.string(forKey: "gitlab.host")
        let store = RefusingKeySecretStore(wrapping: memory, refusing: "github.token")
        let (m, _) = httpModel(store: store, defaults: defaults)
        m.jira.fields.token = "synthetic-replacement-jira"
        m.gitLab.fields.token = "synthetic-replacement-gitlab"
        m.gitHub.fields.token = "synthetic-replacement-github"
        #expect(m.save() != nil)
        #expect(memory.get("jira.token") == jiraRecord && memory.get("gitlab.token") == gitLabRecord)
        #expect(defaults.string(forKey: "jira.site") == jiraAddress && defaults.string(forKey: "gitlab.host") == gitLabAddress)
        #expect(JiraSettings.load(store: memory, defaults: defaults) == nil)
        #expect(GitLabSettings.load(store: memory, defaults: defaults) == nil)
        await m.jira.settled(); await m.gitLab.settled()
        if state == "mismatched" {
            defaults.set(Self.approvedJira.siteURL.absoluteString, forKey: "jira.site")
            defaults.set(Self.approvedGitLab.hostURL.absoluteString, forKey: "gitlab.host")
            let (restored, stub) = httpModel(store: memory, defaults: defaults)
            restored.testConfigured()
            await restored.jira.settled(); await restored.gitLab.settled()
            #expect(stub.requests.count == 2)
            #expect(stub.requests.first { $0.url?.host == "gitlab-a.invalid" }?.value(forHTTPHeaderField: "PRIVATE-TOKEN") == Self.approvedGitLab.token)
            let authorization = "Basic " + Data("person@example.invalid:synthetic-jira-a".utf8).base64EncodedString()
            #expect(stub.requests.first { $0.url?.host == "jira-a.invalid" }?.value(forHTTPHeaderField: "Authorization") == authorization)
        }
    }

    @Test(arguments: ["legacy", "mismatched"])
    func refusedRemovalPreservesUnusableRecordsAndCanBeRetried(state: String) async {
        let memory = MemorySecretStore(), defaults = ScratchDefaults.make()
        saveApprovedConnections(store: memory, defaults: defaults)
        if state == "legacy" {
            memory.set("jira.token", "synthetic-legacy-jira")
            memory.set("gitlab.token", "synthetic-legacy-gitlab")
        } else {
            defaults.set("https://jira-b.invalid", forKey: "jira.site")
            defaults.set("https://gitlab-b.invalid", forKey: "gitlab.host")
        }
        let jiraRecord = memory.get("jira.token"), gitLabRecord = memory.get("gitlab.token")
        let jiraAddress = defaults.string(forKey: "jira.site"), gitLabAddress = defaults.string(forKey: "gitlab.host")
        let store = RefusingKeySecretStore(wrapping: memory, refusing: "gitlab.token")
        let (m, stub) = httpModel(store: store, defaults: defaults)
        m.jira.disconnect(); m.gitLab.disconnect()
        #expect(m.save() == "Couldn’t remove the GitLab token from the Keychain")
        #expect(memory.get("jira.token") == jiraRecord && memory.get("gitlab.token") == gitLabRecord)
        #expect(defaults.string(forKey: "jira.site") == jiraAddress && defaults.string(forKey: "gitlab.host") == gitLabAddress)
        await m.jira.settled(); await m.gitLab.settled()
        #expect(stub.requests.isEmpty)
        store.refused = nil
        #expect(m.save() == nil)
        #expect(memory.get("jira.token") == nil && memory.get("gitlab.token") == nil)
        #expect(defaults.string(forKey: "jira.site") == nil && defaults.string(forKey: "gitlab.host") == nil)
    }

    @Test(arguments: ["jira.token", "gitlab.token"])
    func anUnavailableSnapshotStopsEveryWriteEvenIfTheNextReadSucceeds(key: String) {
        let memory = MemorySecretStore(), defaults = ScratchDefaults.make()
        saveApprovedConnections(store: memory, defaults: defaults)
        let store = OnceUnreadableSecretStore(wrapping: memory, key: key)
        let m = model(jira: Self.approvedJira, gitLab: Self.approvedGitLab, store: store, defaults: defaults, retestDelay: .seconds(60))
        m.jira.fields.token = "synthetic-replacement-jira"
        m.gitLab.fields.token = "synthetic-replacement-gitlab"
        #expect(m.save() != nil)
        #expect(store.writes == 0)
        #expect(JiraSettings.load(store: memory, defaults: defaults) == Self.approvedJira)
        #expect(GitLabSettings.load(store: memory, defaults: defaults) == Self.approvedGitLab)
        #expect(m.save() == nil)
    }

    static let site = URL(string: "https://example.atlassian.net")!
    static let jira = JiraConfig(siteURL: site, email: "me@example.com", token: "jira-token")
    static let gitLab = GitLabConfig(hostURL: URL(string: "https://git.example.net")!, token: "gl-token")
    static let gitHub = GitHubConfig(token: "gh-token")

    /// The configs each service was tested with. The testers run off the main actor, so the
    /// record is kept behind a lock.
    final class Testers: Sendable {
        private let calls = Mutex<(jira: [JiraConfig], gitLab: [GitLabConfig], gitHub: [GitHubConfig])>(([], [], []))
        var jiraCalls: [JiraConfig] { calls.withLock { $0.jira } }
        var gitLabCalls: [GitLabConfig] { calls.withLock { $0.gitLab } }
        var gitHubCalls: [GitHubConfig] { calls.withLock { $0.gitHub } }
        func tested(_ config: JiraConfig) { calls.withLock { $0.jira.append(config) } }
        func tested(_ config: GitLabConfig) { calls.withLock { $0.gitLab.append(config) } }
        func tested(_ config: GitHubConfig) { calls.withLock { $0.gitHub.append(config) } }
    }

    private func model(jira: JiraConfig? = nil, gitLab: GitLabConfig? = nil, gitHub: GitHubConfig? = nil,
                       store: SecretStore = MemorySecretStore(),
                       defaults: UserDefaults = ScratchDefaults.make(), testers: Testers = Testers(),
                       record: ServiceTestRecord = ServiceTestRecord(), retestDelay: Duration = .milliseconds(20),
                       jiraAnswer: @escaping @Sendable () async throws -> String = { "Jira Person" }) -> IntegrationSettingsModel {
        IntegrationSettingsModel(jira: jira, gitLab: gitLab, gitHub: gitHub, store: store, defaults: defaults, record: record,
                                 retestDelay: retestDelay,
                                 testJira: { testers.tested($0); return try await jiraAnswer() },
                                 testGitLab: { testers.tested($0); return "GitLab Person" },
                                 testGitHub: { testers.tested($0); return "octocat" })
    }

    @Test func gitHubSavesAndDisconnectsItsToken() {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        let m = model(store: store, defaults: defaults)
        m.gitHub.fields = GitHubFields(Self.gitHub)
        #expect(m.save() == nil)
        #expect(GitHubSettings.load(store: store) == Self.gitHub)

        let reopened = model(gitHub: Self.gitHub, store: store, defaults: defaults)
        #expect(reopened.gitHub.canDisconnect)
        reopened.gitHub.disconnect()
        #expect(reopened.save() == nil)
        #expect(GitHubSettings.load(store: store) == nil)
    }

    @Test func aSavedGitHubTokenIsTestedOnOpeningAndAfterTypingPauses() async {
        let testers = Testers()
        let m = model(gitHub: Self.gitHub, testers: testers)
        m.testConfigured()
        await eventually { m.gitHub.test == .connected("octocat") }
        #expect(testers.gitHubCalls == [Self.gitHub])
        m.gitHub.fields.token = "gh-other"
        await eventually { testers.gitHubCalls.count == 2 }
        #expect(testers.gitHubCalls.last == GitHubConfig(token: "gh-other"))
    }

    @Test func aBlankGitHubCardSavesNothing() {
        let store = MemorySecretStore()
        let m = model(store: store)
        m.gitHub.fields.token = "   "
        #expect(m.save() == nil)
        #expect(GitHubSettings.load(store: store) == nil)
    }

    @Test func blankFieldsSaveNothing() {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        let m = model(store: store, defaults: defaults)
        #expect(m.save() == nil)
        #expect(JiraSettings.load(store: store, defaults: defaults) == nil)
        #expect(GitLabSettings.load(store: store, defaults: defaults) == nil)
    }

    @Test func saveStoresEachTypedServiceBehindTheSecretStore() {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        let m = model(store: store, defaults: defaults)
        m.jira.fields = JiraFields(Self.jira)
        m.gitLab.fields = GitLabFields(Self.gitLab)
        #expect(m.save() == nil)
        #expect(JiraSettings.load(store: store, defaults: defaults) == Self.jira)
        #expect(GitLabSettings.load(store: store, defaults: defaults) == Self.gitLab)
    }

    /// A URL without a host is refused before anything is stored — neither service is half-saved.
    @Test func anInvalidURLIsRefusedAndNothingIsStored() {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        let m = model(store: store, defaults: defaults)
        m.jira.fields.site = "not a url"
        m.jira.fields.email = "me@example.com"
        #expect(m.save() == "Enter a valid Jira site URL")
        m.jira.fields = JiraFields(nil)
        m.gitLab.fields.token = "gl-token"
        m.gitLab.fields.host = "gitlab"
        #expect(m.save() == "Enter a valid GitLab host URL")
        #expect(JiraSettings.load(store: store, defaults: defaults) == nil)
        #expect(GitLabSettings.load(store: store, defaults: defaults) == nil)
    }

    @Test func aRefusingKeychainIsSaid() {
        let m = model(store: RefusingSecretStore())
        m.gitLab.fields = GitLabFields(Self.gitLab)
        #expect(m.save() == "Couldn’t save the GitLab token to the Keychain")
        m.jira.fields = JiraFields(Self.jira)
        #expect(m.save() == "Couldn’t save the API token to the Keychain")
    }

    /// Opening tests only the services with enough filled in, and each answer lands on its card.
    @Test func openingTestsEachConfiguredServiceOnItsOwnCard() async {
        let testers = Testers()
        let m = model(jira: Self.jira, testers: testers)
        #expect(m.jira.status == SettingsStatus(.idle, "Not tested yet"))
        #expect(m.gitLab.status == SettingsStatus(.idle, "Not set up"))
        m.testConfigured()
        await eventually { m.jira.test != .running }
        #expect(m.jira.status == SettingsStatus(.ready, "Connected as Jira Person"))
        #expect(m.gitLab.test == nil)
        #expect(testers.jiraCalls == [Self.jira])
        #expect(testers.gitLabCalls.isEmpty)
    }

    /// An edit clears the card's answer at once and, once typing pauses, tests the new fields —
    /// once, however many keystrokes came before the pause.
    @Test func anEditClearsTheAnswerAndRetestsOnceTypingPauses() async {
        let testers = Testers()
        let m = model(testers: testers)
        m.gitLab.fields.host = "https://git.example.net"
        m.gitLab.fields.token = "gl"
        m.gitLab.fields.token = "gl-token"
        #expect(m.gitLab.test == nil)
        await eventually { m.gitLab.test == .connected("GitLab Person") }
        #expect(m.gitLab.test == .connected("GitLab Person"))
        #expect(testers.gitLabCalls == [Self.gitLab])

        m.gitLab.fields.token = "gl-token-2"
        #expect(m.gitLab.test == nil, "the answer was for the fields before the edit")
    }

    /// A test still running when the fields change answers for fields no longer shown: dropped.
    @Test func anAnswerForEditedFieldsIsDropped() async {
        let gate = Gate()
        // A retest far off, so the only answer that could land is the stale one.
        let m = model(jira: Self.jira, retestDelay: .seconds(60), jiraAnswer: { await gate.wait(); return "Stale" })
        m.jira.runTest()
        #expect(m.jira.test == .running)
        m.jira.fields.email = "other@example.com"
        await gate.open()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(m.jira.test == nil)
    }

    /// Disconnect is offered only over credentials saved earlier, and once pressed it is gone.
    @Test func disconnectIsOfferedOverSavedCredentialsOnly() {
        let m = model(jira: Self.jira)
        #expect(m.jira.canDisconnect)
        #expect(!m.gitLab.canDisconnect)
        m.jira.disconnect()
        #expect(m.jira.fields == JiraFields(nil))
        #expect(m.jira.status == SettingsStatus(.idle, "Not set up"))
        #expect(!m.jira.canDisconnect)
    }

    /// Save removes the saved site or host and the Keychain token of each disconnected service.
    @Test func saveRemovesADisconnectedService() {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        JiraSettings.save(Self.jira, store: store, defaults: defaults)
        GitLabSettings.save(Self.gitLab, store: store, defaults: defaults)
        let m = model(jira: Self.jira, gitLab: Self.gitLab, store: store, defaults: defaults)
        m.jira.disconnect()
        m.gitLab.disconnect()
        #expect(m.save() == nil)
        #expect(JiraSettings.load(store: store, defaults: defaults) == nil)
        #expect(GitLabSettings.load(store: store, defaults: defaults) == nil)
        #expect(store.get("jira.token") == nil)
        #expect(store.get("gitlab.token") == nil)
        #expect(defaults.string(forKey: "jira.site") == nil)
        #expect(defaults.string(forKey: "gitlab.host") == nil)
    }

    /// Nothing is removed until Save: a sheet cancelled after Disconnect leaves everything saved.
    @Test func disconnectWithoutSaveKeepsEverything() {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        JiraSettings.save(Self.jira, store: store, defaults: defaults)
        let m = model(jira: Self.jira, store: store, defaults: defaults)
        m.jira.disconnect()
        #expect(JiraSettings.load(store: store, defaults: defaults) == Self.jira)
    }

    /// New credentials typed in after Disconnect are what Save stores.
    @Test func credentialsTypedAfterDisconnectAreSaved() {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        JiraSettings.save(Self.jira, store: store, defaults: defaults)
        let m = model(jira: Self.jira, store: store, defaults: defaults)
        m.jira.disconnect()
        let other = JiraConfig(siteURL: URL(string: "https://other.atlassian.net")!, email: "you@example.com", token: "t2")
        m.jira.fields = JiraFields(other)
        #expect(m.save() == nil)
        #expect(JiraSettings.load(store: store, defaults: defaults) == other)
    }

    @Test func aRefusingKeychainIsSaidOnRemovalToo() {
        let m = model(gitLab: Self.gitLab, store: RefusingSecretStore())
        m.gitLab.disconnect()
        #expect(m.save() == "Couldn’t remove the GitLab token from the Keychain")
    }

    /// A card that cannot save stops the whole Save before anything is written: a Disconnect on
    /// Jira, and a new GitLab host mistyped, leave Jira's credentials where they were, so Cancel
    /// keeps everything.
    @Test func aFailingLaterCardLeavesEarlierCredentialsUntouched() {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        JiraSettings.save(Self.jira, store: store, defaults: defaults)
        let m = model(jira: Self.jira, store: store, defaults: defaults)
        m.jira.disconnect()
        m.gitLab.fields.host = "gitlab"
        m.gitLab.fields.token = "gl-token"
        #expect(m.save() == "Enter a valid GitLab host URL")
        #expect(JiraSettings.load(store: store, defaults: defaults) == Self.jira)
        #expect(GitLabSettings.load(store: store, defaults: defaults) == nil)

        let other = JiraConfig(siteURL: URL(string: "https://other.atlassian.net")!, email: "you@example.com", token: "t2")
        m.jira.fields = JiraFields(other)
        #expect(m.save() == "Enter a valid GitLab host URL")
        #expect(JiraSettings.load(store: store, defaults: defaults) == Self.jira)
    }

    /// Once the failing card is fixed, the same Save writes everything it held back.
    @Test func fixingTheFailingCardLetsTheWholeSaveThrough() {
        let store = MemorySecretStore(), defaults = ScratchDefaults.make()
        JiraSettings.save(Self.jira, store: store, defaults: defaults)
        let m = model(jira: Self.jira, store: store, defaults: defaults)
        m.jira.disconnect()
        m.gitLab.fields.host = "gitlab"
        m.gitLab.fields.token = "gl-token"
        #expect(m.save() != nil)
        m.gitLab.fields = GitLabFields(Self.gitLab)
        #expect(m.save() == nil)
        #expect(JiraSettings.load(store: store, defaults: defaults) == nil)
        #expect(GitLabSettings.load(store: store, defaults: defaults) == Self.gitLab)
    }

    /// A Keychain that refuses a later card's write puts back what Save had already written, and
    /// the model's own record of what is saved stays as it was.
    @Test func aRefusedWritePutsBackTheEarlierWritesOfThisSave() {
        let memory = MemorySecretStore(), defaults = ScratchDefaults.make()
        JiraSettings.save(Self.jira, store: memory, defaults: defaults)
        let store = RefusingKeySecretStore(wrapping: memory, refusing: "gitlab.token")
        let record = ServiceTestRecord()
        let m = model(jira: Self.jira, store: store, defaults: defaults, record: record)
        m.jira.disconnect()
        m.gitLab.fields = GitLabFields(Self.gitLab)
        m.gitHub.fields = GitHubFields(Self.gitHub)
        #expect(m.save() == "Couldn’t save the GitLab token to the Keychain")
        #expect(JiraSettings.load(store: memory, defaults: defaults) == Self.jira)
        #expect(GitLabSettings.load(store: memory, defaults: defaults) == nil)
        #expect(GitHubSettings.load(store: memory) == nil)

        // A second Save, with the Keychain willing, still sees Jira as saved and stores the rest.
        store.refused = nil
        #expect(m.save() == nil)
        #expect(JiraSettings.load(store: memory, defaults: defaults) == nil)
        #expect(GitLabSettings.load(store: memory, defaults: defaults) == Self.gitLab)
        #expect(GitHubSettings.load(store: memory) == Self.gitHub)
    }

    /// An earlier card's write that did land is undone when a later one is refused.
    @Test func anEarlierNewConfigIsUndoneWhenALaterWriteIsRefused() {
        let memory = MemorySecretStore(), defaults = ScratchDefaults.make()
        let store = RefusingKeySecretStore(wrapping: memory, refusing: "github.token")
        let m = model(store: store, defaults: defaults)
        m.jira.fields = JiraFields(Self.jira)
        m.gitLab.fields = GitLabFields(Self.gitLab)
        m.gitHub.fields = GitHubFields(Self.gitHub)
        #expect(m.save() == "Couldn’t save the GitHub token to the Keychain")
        #expect(JiraSettings.load(store: memory, defaults: defaults) == nil)
        #expect(GitLabSettings.load(store: memory, defaults: defaults) == nil)
        #expect(memory.get("jira.token") == nil)
        #expect(defaults.string(forKey: "jira.site") == nil)
    }

    /// A replaced config is put back as it was, not removed: Jira saved as A and typed in as B, then
    /// GitLab refused, leaves A in the Keychain and the defaults.
    @Test func aReplacedConfigIsPutBackWhenALaterWriteIsRefused() {
        let memory = MemorySecretStore(), defaults = ScratchDefaults.make()
        JiraSettings.save(Self.jira, store: memory, defaults: defaults)
        let store = RefusingKeySecretStore(wrapping: memory, refusing: "gitlab.token")
        let m = model(jira: Self.jira, store: store, defaults: defaults)
        let other = JiraConfig(siteURL: URL(string: "https://other.atlassian.net")!, email: "you@example.com", token: "t2")
        m.jira.fields = JiraFields(other)
        m.gitLab.fields = GitLabFields(Self.gitLab)
        #expect(m.save() == "Couldn’t save the GitLab token to the Keychain")
        #expect(JiraSettings.load(store: memory, defaults: defaults) == Self.jira)
        #expect(JiraSettings.load(store: memory, defaults: defaults)?.token == Self.jira.token)
        #expect(defaults.string(forKey: "jira.site") == Self.site.absoluteString)
    }

    /// A Save that fails — a card that cannot save, or a write the Keychain refuses — leaves what
    /// Settings opens on next as it was: the record of each saved service's last test.
    @Test func aFailedSaveLeavesTheTestRecordUntouched() {
        let memory = MemorySecretStore(), defaults = ScratchDefaults.make()
        JiraSettings.save(Self.jira, store: memory, defaults: defaults)
        let store = RefusingKeySecretStore(wrapping: memory, refusing: "gitlab.token")
        let record = ServiceTestRecord()
        record.jiraFailed = true
        let m = model(jira: Self.jira, store: store, defaults: defaults, record: record)
        m.jira.disconnect()
        m.gitLab.fields.host = "gitlab"
        m.gitLab.fields.token = "gl-token"
        #expect(m.save() == "Enter a valid GitLab host URL")
        #expect(record.jiraFailed && !record.gitLabFailed)

        m.gitLab.fields = GitLabFields(Self.gitLab)
        #expect(m.save() == "Couldn’t save the GitLab token to the Keychain")
        #expect(record.jiraFailed && !record.gitLabFailed, "a removed Jira would have cleared its flag")
    }

    /// Putting back an earlier write can itself be refused; the footer then says which service
    /// was left changed rather than only what stopped the Save.
    @Test func anUndoTheKeychainRefusesIsSaid() {
        let memory = MemorySecretStore(), defaults = ScratchDefaults.make()
        // Jira's token lands; every write after it — GitLab's, then Jira's undo — is refused.
        let store = CountingSecretStore(wrapping: memory, allowing: 1)
        let m = model(store: store, defaults: defaults)
        m.jira.fields = JiraFields(Self.jira)
        m.gitLab.fields = GitLabFields(Self.gitLab)
        #expect(m.save() == "Couldn’t save the GitLab token to the Keychain and couldn’t put back the Jira settings")

        // Two earlier writes left changed are both named.
        let both = model(store: CountingSecretStore(wrapping: MemorySecretStore(), allowing: 2), defaults: ScratchDefaults.make())
        both.jira.fields = JiraFields(Self.jira)
        both.gitLab.fields = GitLabFields(Self.gitLab)
        both.gitHub.fields = GitHubFields(Self.gitHub)
        #expect(both.save() == "Couldn’t save the GitHub token to the Keychain and couldn’t put back the Jira and GitLab settings")
    }

    /// A saved service's test answer is remembered for the next opening; a test of fields not yet
    /// saved is not, until Save stores them.
    @Test func aSavedServicesLastTestIsRemembered() async {
        let record = ServiceTestRecord()
        let failing = model(jira: Self.jira, record: record, jiraAnswer: { throw URLError(.userAuthenticationRequired) })
        failing.testConfigured()
        await eventually { failing.jira.test != .running }
        #expect(record.jiraFailed)
        #expect(record.anyFailed)

        let passing = model(jira: Self.jira, record: record)
        passing.testConfigured()
        await eventually { passing.jira.test != .running }
        #expect(!record.jiraFailed)

        let unsaved = model(record: record, jiraAnswer: { throw URLError(.userAuthenticationRequired) })
        unsaved.jira.fields = JiraFields(Self.jira)
        unsaved.jira.runTest()
        await eventually { unsaved.jira.test != .running }
        #expect(!record.jiraFailed, "those fields were never saved")
        #expect(unsaved.save() == nil)
        #expect(record.jiraFailed, "saved now, and their last test failed")

        unsaved.jira.disconnect()
        #expect(unsaved.save() == nil)
        #expect(!record.jiraFailed, "a removed service has no last test")
    }

    @Test func aURLWithoutAHostFailsItsTestAtOnce() {
        let m = model()
        m.jira.fields.site = "nope"
        m.jira.runTest()
        #expect(m.jira.test == .failed("Enter a valid Jira site URL"))
    }
}

private actor Gate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() { isOpen = true; waiters.forEach { $0.resume() }; waiters = [] }
}

private final class RefusingSecretStore: SecretStore {
    func get(_ key: String) -> String? { nil }
    func set(_ key: String, _ value: String?) -> Bool { false }
}

private final class OnceUnreadableSecretStore: SecretStore {
    private let wrapped: SecretStore
    private var unavailable: String?
    private(set) var writes = 0
    init(wrapping wrapped: SecretStore, key: String) { self.wrapped = wrapped; unavailable = key }
    func get(_ key: String) -> String? { wrapped.get(key) }
    func read(_ key: String) -> SecretRead {
        if key == unavailable { unavailable = nil; return .unavailable }
        return wrapped.read(key)
    }
    func set(_ key: String, _ value: String?) -> Bool {
        writes += 1
        return wrapped.set(key, value)
    }
}

/// A store that refuses writes to one key and passes the rest to a real one.
private final class RefusingKeySecretStore: SecretStore {
    private let wrapped: SecretStore
    var refused: String?
    init(wrapping wrapped: SecretStore, refusing key: String) { self.wrapped = wrapped; refused = key }
    func get(_ key: String) -> String? { wrapped.get(key) }
    func set(_ key: String, _ value: String?) -> Bool { key == refused ? false : wrapped.set(key, value) }
}

/// A store that takes the first `allowing` writes and refuses every one after.
private final class CountingSecretStore: SecretStore {
    private let wrapped: SecretStore
    private var remaining: Int
    private(set) var writes = 0
    init(wrapping wrapped: SecretStore, allowing count: Int) { self.wrapped = wrapped; remaining = count }
    func get(_ key: String) -> String? { wrapped.get(key) }
    func set(_ key: String, _ value: String?) -> Bool {
        writes += 1
        guard remaining > 0 else { return false }
        remaining -= 1
        return wrapped.set(key, value)
    }
}

/// A store whose every write takes a fifth of a second.
private final class SlowSecretStore: SecretStore {
    private let wrapped = MemorySecretStore()
    func get(_ key: String) -> String? { wrapped.get(key) }
    func set(_ key: String, _ value: String?) -> Bool {
        Thread.sleep(forTimeInterval: 0.2)
        return wrapped.set(key, value)
    }
}

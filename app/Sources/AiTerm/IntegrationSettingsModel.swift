import Foundation
import SwiftUI
import AiTermCore

/// A service's Settings fields as typed, and what they add up to.
protocol ServiceFields: Equatable {
    associatedtype Config: Equatable & Sendable
    /// The connection these fields describe, or `nil` while the URL has no valid HTTP origin.
    var config: Config? { get }
    /// Enough to test: a URL with a host and every credential filled in.
    var isConfigured: Bool { get }
    /// Anything typed at all, the untouched `https://` aside. Blank fields save nothing; anything
    /// else must make a valid connection to save.
    var hasInput: Bool { get }
    /// The fields for `config`; for `nil`, as a card with nothing saved opens.
    init(_ config: Config?)
    /// The origin the URL field names; `nil` for an invalid URL or a fixed-origin service.
    var origin: CredentialOrigin? { get }
    /// A saved key the person confirmed for `origin`. Manual entry and origin changes clear it.
    var savedKey: ApprovedSavedKey? { get set }
    /// Nothing typed in the credential field, so a confirmed saved key may stand in for it.
    var awaitsCredential: Bool { get }
}

extension ServiceFields {
    var origin: CredentialOrigin? { nil }
    var savedKey: ApprovedSavedKey? { get { nil } set {} }
    var awaitsCredential: Bool { false }
    /// The confirmed key stands in only while nothing is typed and the field still names its origin.
    var usesSavedKey: Bool {
        guard awaitsCredential, let savedKey, let origin else { return false }
        return savedKey.origin == origin
    }
}

/// What the URL field starts on, so the person types only the host.
private let urlPrefix = "https://"

private func fieldOrigin(_ address: String) -> CredentialOrigin? {
    URL(string: address).flatMap(CredentialOrigin.init)
}

private func typed(_ values: [String]) -> Bool {
    values.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

struct JiraFields: ServiceFields {
    var site: String {
        didSet { if fieldOrigin(site) != fieldOrigin(oldValue) { token = ""; savedKey = nil } }
    }
    var email: String
    var token: String {
        didSet { if !token.isEmpty { savedKey = nil } }
    }
    var savedKey: ApprovedSavedKey?

    init(_ config: JiraConfig?) {
        site = config?.siteURL.absoluteString ?? urlPrefix
        email = config?.email ?? ""
        token = config?.token ?? ""
    }

    var origin: CredentialOrigin? { fieldOrigin(site) }
    var awaitsCredential: Bool { token.isEmpty }
    var config: JiraConfig? {
        URL(string: site).flatMap {
            CredentialOrigin($0) == nil ? nil : JiraConfig(siteURL: $0, email: email, token: usesSavedKey ? savedKey?.token ?? "" : token)
        }
    }
    var isConfigured: Bool { config != nil && typed([email]) && (typed([token]) || usesSavedKey) }
    var hasInput: Bool { typed([site == urlPrefix ? "" : site, email, token]) || savedKey != nil }
}

struct GitLabFields: ServiceFields {
    var host: String {
        didSet { if fieldOrigin(host) != fieldOrigin(oldValue) { token = ""; savedKey = nil } }
    }
    var token: String {
        didSet { if !token.isEmpty { savedKey = nil } }
    }
    var savedKey: ApprovedSavedKey?

    init(_ config: GitLabConfig?) {
        host = config?.hostURL.absoluteString ?? urlPrefix
        token = config?.token ?? ""
    }

    var origin: CredentialOrigin? { fieldOrigin(host) }
    var awaitsCredential: Bool { token.isEmpty }
    var config: GitLabConfig? {
        URL(string: host).flatMap {
            CredentialOrigin($0) == nil ? nil : GitLabConfig(hostURL: $0, token: usesSavedKey ? savedKey?.token ?? "" : token)
        }
    }
    var isConfigured: Bool { config != nil && (typed([token]) || usesSavedKey) }
    var hasInput: Bool { typed([host == urlPrefix ? "" : host, token]) || savedKey != nil }
}

/// GitHub is github.com only: the token is the whole connection, so there is no URL to get wrong.
struct GitHubFields: ServiceFields {
    var token: String

    init(_ config: GitHubConfig?) { token = config?.token ?? "" }

    var config: GitHubConfig? { GitHubConfig(token: token.trimmingCharacters(in: .whitespacesAndNewlines)) }
    var isConfigured: Bool { !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var hasInput: Bool { typed([token]) }
}

/// Whether each saved service's last connection test failed, which the tab Settings opens on reads.
/// Held for the app's run: every opening tests again anyway, so this only has to outlive one
/// presentation of the form until the next.
@MainActor
final class ServiceTestRecord {
    static let shared = ServiceTestRecord()
    var jiraFailed = false
    var gitLabFailed = false
    var gitHubFailed = false
    var anyFailed: Bool { jiraFailed || gitLabFailed || gitHubFailed }
}

extension ConnectionTest {
    var failed: Bool { if case .failed = self { true } else { false } }
}

/// One service's card: its fields and the answer of its last connection test. The test runs when
/// Settings opens and again once the fields stop changing; there is no Test button.
@MainActor
@Observable
final class ServiceConnection<Fields: ServiceFields> {
    /// A real edit clears the answer and cancels older work before scheduling a retest.
    var fields: Fields {
        didSet { if fields != oldValue { edited() } }
    }
    private(set) var test: ConnectionTest?
    /// Disconnect removes the setup only when Save succeeds; Cancel keeps the persisted state.
    private(set) var disconnecting = false
    /// A persisted setup can be removed even while its credential is unusable.
    private(set) var isSaved: Bool
    /// What the card says while the URL cannot identify a valid HTTP origin.
    let invalidURL: String
    /// What the card and Save say while the origin lacks its required credentials.
    let requiredCredentials: String
    /// Hears current test answers, with the immutable configuration they tested.
    @ObservationIgnored var answered: ((Fields.Config, ConnectionTest) -> Void)?
    private let connect: @Sendable (Fields.Config) async throws -> String
    private let retestDelay: Duration
    /// An injected debounce wait lets tests join attempted work without timing-based absence checks.
    private let waitToRetest: @Sendable (Duration) async throws -> Void
    /// Authority is rechecked after this dispatch boundary returns.
    private let beforeTest: @Sendable () async -> Void
    /// Explains unusable opening credentials; edits hide it and a successful Save clears it.
    private var openingNotice: String?
    /// The token-only key this card opened with, until a Save replaces it or it is found changed.
    private(set) var legacyKey: SavedKeyFingerprint?
    /// The confirmation alert is up; the card offers no second one meanwhile.
    private(set) var confirmingSavedKey = false
    /// Reads this card's stored secret off the main actor; `nil` for a service with no saved-key reuse.
    @ObservationIgnored private let readSavedKey: (@MainActor () async -> SecretRead)?
    /// The native question naming `origin`; `true` only for an explicit Use Saved Key.
    @ObservationIgnored private let confirmSavedKey: @MainActor (CredentialOrigin) async -> Bool
    static var savedKeyChanged: String { "The saved key changed. Enter a credential for this origin" }
    static var savedKeyUnreadable: String { "Couldn’t read the saved key from the Keychain" }
    /// The opening or last-saved fields, including metadata that cannot yield a configured client.
    private var initialFields: Fields
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var retest: Task<Void, Never>?
    @ObservationIgnored private var testing: Task<Void, Never>?

    init(fields: Fields, isSaved: Bool, invalidURL: String, requiredCredentials: String,
         openingNotice: String? = nil, legacyKey: SavedKeyFingerprint? = nil,
         readSavedKey: (@MainActor () async -> SecretRead)? = nil,
         confirmSavedKey: @escaping @MainActor (CredentialOrigin) async -> Bool = { _ in false },
         retestDelay: Duration,
         waitToRetest: @escaping @Sendable (Duration) async throws -> Void,
         beforeTest: @escaping @Sendable () async -> Void,
         connect: @escaping @Sendable (Fields.Config) async throws -> String) {
        self.fields = fields; initialFields = fields; self.isSaved = isSaved
        self.invalidURL = invalidURL; self.requiredCredentials = requiredCredentials
        self.openingNotice = openingNotice; self.legacyKey = legacyKey
        self.readSavedKey = readSavedKey; self.confirmSavedKey = confirmSavedKey
        self.retestDelay = retestDelay
        self.waitToRetest = waitToRetest; self.beforeTest = beforeTest; self.connect = connect
    }

    /// Untouched unusable cards can stay inert while another card is saved.
    /// An empty card stays one with its address typed and taken out again, the `https://` it began with included.
    var hasEdits: Bool { fields != initialFields && (fields.hasInput || initialFields.hasInput) }
    /// Whether the card says anything else than what is saved: an edit, complete or not, or a Disconnect not saved yet.
    var differs: Bool { hasEdits || (disconnecting && !fields.hasInput) }
    var status: SettingsStatus {
        if let openingNotice, !hasEdits, test == nil, !disconnecting {
            return SettingsStatus(.attention, openingNotice)
        }
        return IntegrationCardPresentation.status(configured: fields.isConfigured, test: test)
    }
    /// Removal stays available for an unusable saved setup until Disconnect is pressed.
    var canDisconnect: Bool { isSaved && !disconnecting }

    /// Clears the card without touching storage. Save removes it; Cancel preserves it.
    func disconnect() {
        fields = Fields(nil)
        disconnecting = true
    }

    /// Establishes a new baseline only after every service write has succeeded.
    func saved(hasSetup: Bool) {
        initialFields = fields; isSaved = hasSetup; disconnecting = false; openingNotice = nil; legacyKey = nil
    }

    /// Offered for a token-only key saved before origins were bound, while the card names a valid
    /// origin and nothing is typed in its credential field.
    var canUseSavedKey: Bool {
        legacyKey != nil && readSavedKey != nil && !disconnecting && !confirmingSavedKey
            && fields.origin != nil && fields.awaitsCredential && fields.savedKey == nil
    }

    /// Asks before the saved key may leave the Keychain, naming the origin shown now. The answer
    /// counts only when neither the fields nor the stored bytes changed while it was asked and read:
    /// the revision is checked after the read, just before the approval is installed.
    @discardableResult
    func useSavedKey() async -> Bool {
        guard canUseSavedKey, let fingerprint = legacyKey, let origin = fields.origin, let readSavedKey else { return false }
        let asked = revision
        confirmingSavedKey = true
        defer { confirmingSavedKey = false }
        guard await confirmSavedKey(origin) else { return false }
        let check = ApprovedSavedKey.approve(await readSavedKey(), fingerprint: fingerprint, origin: origin)
        guard revision == asked, fields.origin == origin, fields.awaitsCredential, fields.savedKey == nil,
              !disconnecting else { return false }
        switch check {
        case .current(let key):
            fields.savedKey = key
            return true
        case .changed:
            legacyKey = nil
            test = .failed(Self.savedKeyChanged)
        case .unavailable:
            test = .failed(Self.savedKeyUnreadable)
        }
        return false
    }

    /// Rechecks a confirmed key in the Keychain before a request carries it. A change drops the
    /// approval, which also cancels the test that asked.
    private func savedKeyIsCurrent(_ key: ApprovedSavedKey, revision current: Int) async -> Bool {
        guard let readSavedKey else { return false }
        let check = key.check(await readSavedKey())
        guard !Task.isCancelled, revision == current, fields.savedKey == key else { return false }
        if check == .current(key) { return true }
        fields.savedKey = nil
        if check == .changed { legacyKey = nil }
        test = .failed(check == .changed ? Self.savedKeyChanged : Self.savedKeyUnreadable)
        return false
    }

    /// Recheck authority after queued work wakes; the client receives one immutable configuration.
    @discardableResult
    func runTest() -> Task<Void, Never>? {
        guard let config = fields.config else { test = .failed(invalidURL); return nil }
        guard fields.isConfigured else { test = .failed(requiredCredentials); return nil }
        testing?.cancel()
        let current = revision
        test = .running
        let work = Task { [weak self, beforeTest, connect] in
            await beforeTest()
            guard !Task.isCancelled, let self, self.revision == current,
                  self.fields.isConfigured, self.fields.config == config else { return }
            if self.fields.usesSavedKey, let key = self.fields.savedKey {
                guard await self.savedKeyIsCurrent(key, revision: current) else { return }
            }
            let outcome: ConnectionTest
            do { outcome = .connected(try await connect(config)) }
            catch { outcome = .failed(error.localizedDescription) }
            guard !Task.isCancelled, self.revision == current, self.fields.config == config else { return }
            self.test = outcome
            self.answered?(config, outcome)
        }
        testing = work
        return work
    }

    /// Tests join attempted debounce and client work before asserting that nothing was sent.
    func settled() async {
        await retest?.value
        await testing?.value
    }

    /// A retest acts only on current complete fields. Weak ownership prevents a closed card
    /// from starting a new request when its debounce wakes.
    private func edited() {
        revision += 1
        test = nil
        testing?.cancel()
        retest?.cancel()
        retest = Task { [weak self, retestDelay, waitToRetest] in
            do { try await waitToRetest(retestDelay) } catch { return }
            guard !Task.isCancelled, let self, self.test == nil, self.fields.isConfigured else { return }
            self.runTest()
        }
    }
}

/// Owns the Integrations tab: the Jira, GitLab and GitHub fields as typed, each card's connection test,
/// and the Keychain writes Save makes. The view renders the connections and starts these actions,
/// as `HarnessSettingsModel` does for the Agents tab. Nothing here is drawn but the cards, which
/// each card observes for itself, so this needs no observing of its own.
@MainActor
final class IntegrationSettingsModel {
    let jira: ServiceConnection<JiraFields>
    let gitLab: ServiceConnection<GitLabFields>
    let gitHub: ServiceConnection<GitHubFields>
    private let store: SecretStore
    private let defaults: UserDefaults
    private let record: ServiceTestRecord
    /// What is saved now: only a test of these counts as a saved service's last test.
    private var savedJira: JiraConfig?
    private var savedGitLab: GitLabConfig?
    private var savedGitHub: GitHubConfig?

    /// `store` and `defaults` are where Save writes; the testers are the real clients unless a test
    /// stands in for them.
    init(jira: JiraConfig?, gitLab: GitLabConfig?, gitHub: GitHubConfig? = nil, store: SecretStore = Keychain.shared, defaults: UserDefaults = .standard,
         prepared: IntegrationSettingsState = .empty,
         // Without a prompter, as in previews and snapshots, every saved-key question is declined.
         prompter: (any Prompter)? = nil,
         readSecret: (@MainActor (String) async -> SecretRead)? = nil,
         record: ServiceTestRecord = ServiceTestRecord(), retestDelay: Duration = .seconds(1),
         waitToRetest: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         beforeTest: @escaping @Sendable () async -> Void = {},
         testJira: @escaping @Sendable (JiraConfig) async throws -> String = { try await JiraClient(config: $0).testConnection() },
         testGitLab: @escaping @Sendable (GitLabConfig) async throws -> String = { try await GitLabClient.testConnection(config: $0) },
         testGitHub: @escaping @Sendable (GitHubConfig) async throws -> String = { try await GitHubClient.testConnection(config: $0) }) {
        var jiraFields = JiraFields(jira), gitLabFields = GitLabFields(gitLab)
        if jira == nil {
            jiraFields.site = prepared.jira.address ?? urlPrefix
            jiraFields.email = prepared.jira.email ?? ""
        }
        if gitLab == nil { gitLabFields.host = prepared.gitLab.address ?? urlPrefix }
        let read = readSecret ?? Self.reader(for: store)
        func confirm(_ service: String) -> @MainActor (CredentialOrigin) async -> Bool {
            { origin in
                guard let prompter else { return false }
                let prompt = AlertPrompt.useSavedKey(service: service, origin: origin)
                let answer = await prompter.ask(prompt)
                return prompt.buttons.indices.contains(answer.button) && prompt.buttons[answer.button] == AlertPrompt.useSavedKeyButton
            }
        }
        self.jira = ServiceConnection(fields: jiraFields, isSaved: jira != nil || prepared.jira.hasSavedSetup,
                                      invalidURL: "Enter a valid Jira site URL", requiredCredentials: "Enter Jira email and an API token for this origin",
                                      openingNotice: Self.notice(prepared.jira.state),
                                      legacyKey: jira == nil ? Self.legacyKey(prepared.jira.state) : nil,
                                      readSavedKey: { await read("jira.token") }, confirmSavedKey: confirm("Jira"),
                                      retestDelay: retestDelay,
                                      waitToRetest: waitToRetest, beforeTest: beforeTest, connect: testJira)
        self.gitLab = ServiceConnection(fields: gitLabFields, isSaved: gitLab != nil || prepared.gitLab.hasSavedSetup,
                                        invalidURL: "Enter a valid GitLab host URL", requiredCredentials: "Enter a GitLab access token for this origin",
                                        openingNotice: Self.notice(prepared.gitLab.state),
                                        legacyKey: gitLab == nil ? Self.legacyKey(prepared.gitLab.state) : nil,
                                        readSavedKey: { await read("gitlab.token") }, confirmSavedKey: confirm("GitLab"),
                                        retestDelay: retestDelay,
                                        waitToRetest: waitToRetest, beforeTest: beforeTest, connect: testGitLab)
        self.gitHub = ServiceConnection(fields: GitHubFields(gitHub), isSaved: gitHub != nil, invalidURL: "Enter a GitHub access token",
                                        requiredCredentials: "Enter a GitHub access token", retestDelay: retestDelay,
                                        waitToRetest: waitToRetest, beforeTest: beforeTest, connect: testGitHub)
        self.store = store; self.defaults = defaults; self.record = record
        savedJira = jira; savedGitLab = gitLab; savedGitHub = gitHub
        self.jira.answered = { [weak self] config, outcome in
            guard let self, config == self.savedJira else { return }
            self.record.jiraFailed = outcome.failed
        }
        self.gitLab.answered = { [weak self] config, outcome in
            guard let self, config == self.savedGitLab else { return }
            self.record.gitLabFailed = outcome.failed
        }
        self.gitHub.answered = { [weak self] config, outcome in
            guard let self, config == self.savedGitHub else { return }
            self.record.gitHubFailed = outcome.failed
        }
    }

    /// Whether any card says something else than what is saved.
    var differs: Bool { jira.differs || gitLab.differs || gitHub.differs }

    private static func notice(_ state: IntegrationCredentialState) -> String? {
        switch state {
        case .mismatched(let origin): "Saved credential is approved for \(origin). Enter a credential for this origin."
        case .legacy: "Saved key needs approval for this server"
        case .invalid: "Re-enter your credential for this origin."
        case .unavailable: "Couldn’t read saved credentials from the Keychain."
        case .ready, .missing: nil
        }
    }

    private static func legacyKey(_ state: IntegrationCredentialState) -> SavedKeyFingerprint? {
        if case .legacy(let fingerprint) = state { fingerprint } else { nil }
    }

    /// Reads past the Keychain's in-memory copy, so a key changed outside the app counts as
    /// changed. The Keychain is read off the main actor; an in-memory test store is read in place.
    private static func reader(for store: SecretStore) -> @MainActor (String) async -> SecretRead {
        if let keychain = store as? Keychain {
            return { key in await BackgroundWork.run { keychain.readCurrent(key) } }
        }
        return { key in store.readCurrent(key) }
    }

    /// A result is only true for the moment it was taken, so every opening tests each saved service
    /// again rather than showing a remembered answer.
    func testConfigured() {
        if jira.fields.isConfigured { jira.runTest() }
        if gitLab.fields.isConfigured { gitLab.runTest() }
        if gitHub.fields.isConfigured { gitHub.runTest() }
    }

    /// One card's change, checked and not yet made.
    private struct PendingWrite {
        /// The service the card is for, as a refused undo names it.
        let service: String
        /// Writes the change to the store; `false` when the store refused it.
        let write: () -> Bool
        /// Restores persisted state captured before this Save if a later card's write fails;
        /// `false` when the store refuses the undo too.
        let undo: () -> Bool
        /// Notes the new saved config and the last test that goes with it.
        let commit: () -> Void
        let failure: String
    }

    /// A card whose fields cannot make a connection, with what the card says about it.
    private struct InvalidCard: Error { let message: String }

    /// What Save would do for one card: store what is typed, remove what Disconnect left blank, or
    /// nothing. Throws the card's message while its fields cannot make a connection; nothing is
    /// written here. `saved` and `failed` are where the card's config and last test answer are kept.
    private func pending<Fields: ServiceFields>(
        _ card: ServiceConnection<Fields>, service: String, saved: ReferenceWritableKeyPath<IntegrationSettingsModel, Fields.Config?>,
        failed: ReferenceWritableKeyPath<ServiceTestRecord, Bool>,
        write: @escaping (Fields.Config?) -> Bool, snapshot: (() -> IntegrationSettingsSnapshot?)? = nil,
        restore: ((IntegrationSettingsSnapshot) -> Bool)? = nil,
        saveFailure: String, removeFailure: String
    ) throws(InvalidCard) -> PendingWrite? {
        let before = self[keyPath: saved]
        // Unusable saved setups stay inert while another card or tab is saved.
        if before == nil, card.isSaved, !card.hasEdits, !card.disconnecting { return nil }
        let config: Fields.Config?
        let failure: String
        if card.fields.hasInput {
            guard let candidate = card.fields.config else { throw InvalidCard(message: card.invalidURL) }
            guard card.fields.isConfigured else { throw InvalidCard(message: card.requiredCredentials) }
            guard candidate != before else { return nil }
            config = candidate; failure = saveFailure
        } else {
            guard card.disconnecting else { return nil }
            config = nil; failure = removeFailure
        }
        let undo: () -> Bool
        if let snapshot, let restore {
            guard let persisted = snapshot() else {
                throw InvalidCard(message: "Couldn’t read the saved \(service) credentials from the Keychain")
            }
            // A confirmed key is checked against the same read the undo restores, before any write.
            if card.fields.usesSavedKey, let key = card.fields.savedKey, !persisted.holds(key) {
                throw InvalidCard(message: "The saved \(service) key changed. Enter a credential for this origin")
            }
            undo = { restore(persisted) }
        } else { undo = { write(before) } }
        let testFailed = config != nil && card.test?.failed == true
        return PendingWrite(service: service, write: { write(config) }, undo: undo,
                            commit: { [self] in
                                self[keyPath: saved] = config; record[keyPath: failed] = testFailed
                                card.saved(hasSetup: config != nil)
                            }, failure: failure)
    }

    /// Stores every service with anything typed, Jira first, and removes every service
    /// disconnected and left blank. All or nothing: every card is checked before the first write,
    /// so a card that cannot save leaves the others as they were, and a write the Keychain refuses
    /// puts back the ones made before it. `nil` when all of it was done; else what stopped it, for
    /// the form's footer — and which services stayed changed, if the Keychain refused to put
    /// them back too. Both are optional, so blank fields store nothing.
    func save() -> String? {
        let writes: [PendingWrite]
        do throws(InvalidCard) {
            writes = [
                try pending(jira, service: "Jira", saved: \.savedJira, failed: \.jiraFailed,
                            write: { JiraSettings.save($0, store: self.store, defaults: self.defaults) },
                            snapshot: { JiraSettings.snapshot(store: self.store, defaults: self.defaults, current: self.jira.fields.usesSavedKey) },
                            restore: { JiraSettings.restore($0, store: self.store, defaults: self.defaults) },
                            saveFailure: "Couldn’t save the API token to the Keychain",
                            removeFailure: "Couldn’t remove the API token from the Keychain"),
                try pending(gitLab, service: "GitLab", saved: \.savedGitLab, failed: \.gitLabFailed,
                            write: { GitLabSettings.save($0, store: self.store, defaults: self.defaults) },
                            snapshot: { GitLabSettings.snapshot(store: self.store, defaults: self.defaults, current: self.gitLab.fields.usesSavedKey) },
                            restore: { GitLabSettings.restore($0, store: self.store, defaults: self.defaults) },
                            saveFailure: "Couldn’t save the GitLab token to the Keychain",
                            removeFailure: "Couldn’t remove the GitLab token from the Keychain"),
                try pending(gitHub, service: "GitHub", saved: \.savedGitHub, failed: \.gitHubFailed,
                            write: { GitHubSettings.save($0, store: self.store) },
                            saveFailure: "Couldn’t save the GitHub token to the Keychain",
                            removeFailure: "Couldn’t remove the GitHub token from the Keychain"),
            ].compactMap { $0 }
        } catch {
            return error.message
        }
        for (index, change) in writes.enumerated() where !change.write() {
            // Every undo is tried, in reverse, even after one is refused: each puts back its own service.
            let stuck = writes[..<index].reversed().filter { !$0.undo() }.map(\.service).reversed()
            guard !stuck.isEmpty else { return change.failure }
            return "\(change.failure) and couldn’t put back the \(stuck.joined(separator: " and ")) settings"
        }
        writes.forEach { $0.commit() }
        if !writes.isEmpty {
            NotificationCenter.default.post(name: Self.didSave, object: defaults)
        }
        return nil
    }

    /// Posted with the `UserDefaults` owner when Settings › Integrations saves any connection change.
    static let didSave = Notification.Name("AiTerm.IntegrationSettings.didSave")
}

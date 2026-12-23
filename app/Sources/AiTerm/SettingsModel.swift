import Foundation
import SwiftUI
import AiTermCore

/// Settings for as long as it is open, shown or behind another pane: which tab it is on, everything entered and not
/// saved yet, and what it found when it opened. `differs` is the one answer to whether anything entered is not what is
/// saved: the sidebar's row, Cancel, ⌘W, ⎋ and the zoom each ask it at the moment they are used.
@MainActor
@Observable
final class SettingsModel {
    /// What the Interface tab opens on, and where Save puts the badge switches: the sidebar's rows
    /// read them there, so they redraw without a relaunch.
    @ObservationIgnored private let preferences: InterfacePreferences
    /// Stores the switch and, when it moved, applies it to iTerm2.
    @ObservationIgnored private let setMatchItermBackground: (Bool) -> Void
    /// Stores the size and, when it moved, redraws the sidebar and resizes its window.
    @ObservationIgnored private let setInterfaceSize: (InterfaceSize) -> Void
    /// The Agents tab's. That tab is its one observer, so a probe landing redraws it and not the whole pane.
    let harnessModel: HarnessSettingsModel
    /// Where the Agents tab reads the installed CLIs and Claude's configuration path.
    let agents: AgentIntegrations
    /// Claude Code's and Codex's Messaging, read again for as long as Settings is open.
    let messaging: MessagingChecks
    /// The CLI versions this build was checked with (`compat/verified.json`), a line on each agent's card.
    let verified: CompatVerified
    /// Backpack Mode: the Mac card shows its setup live.
    let backpack: BackpackController
    /// The live state of the chain to iTerm2: a closure, so the card follows a reconnect.
    let itermConnection: () -> ItermConnection
    /// Asks the helper for a fresh snapshot and reads iTerm2's own installation and API setting.
    @ObservationIgnored private let checkIterm: () async -> ItermEnvironment
    /// The Integrations tab's fields and tests.
    let integrations: IntegrationSettingsModel
    /// Settings › Operator's edits.
    let operatorSettings: OperatorSettingsModel

    private(set) var tab: SettingsTab
    /// The agent's card it was asked for at, until Agents has scrolled to it.
    var card: AgentKind?
    /// Which agent picker is open.
    var openPicker: SettingsPicker? {
        didSet { if openPicker != nil { operatorSettings.completions.close() } }
    }
    var matchItermBackground: Bool
    var badgeDetails: BadgeDetails
    /// The size picked here and not saved, and the one it takes the place of. A pick shows in the sidebar at once.
    private var pickedSize: (now: InterfaceSize, before: InterfaceSize)?
    /// What stopped the last Save, said about the tab it is on.
    private(set) var refusal: String?
    private(set) var itermEnvironment: ItermEnvironment?
    private(set) var itermTesting = false
    @ObservationIgnored private var work: [Task<Void, Never>] = []

    init(jiraConfig: JiraConfig?, gitLabConfig: GitLabConfig?, gitHubConfig: GitHubConfig? = nil,
         preparedIntegrations: IntegrationSettingsState = .empty, harnessModel: HarnessSettingsModel,
         // The default is for previews and tests only: the app must pass its own integrations.
         agents: AgentIntegrations = .inert(),
         messaging: MessagingChecks = .inert(),
         verified: CompatVerified = .bundled(),
         itermConnection: @escaping () -> ItermConnection,
         checkIterm: @escaping () async -> ItermEnvironment,
         preferences: InterfacePreferences,
         setMatchItermBackground: @escaping (Bool) -> Void,
         setInterfaceSize: @escaping (InterfaceSize) -> Void,
         tab: SettingsTab? = nil, card: AgentKind? = nil,
         testRecord: ServiceTestRecord = .shared,
         // Asks before a saved key is reused; without one, as in previews and snapshots, nothing is approved.
         prompter: (any Prompter)? = nil,
         backpack: BackpackController = .inert(),
         operatorSettings: OperatorSettingsModel? = nil,
         integrations: IntegrationSettingsModel? = nil) {
        self.tab = card != nil ? .agents : tab ?? .opening(iterm: itermConnection(), serviceTestFailed: testRecord.anyFailed)
        self.card = card
        self.harnessModel = harnessModel
        self.agents = agents
        self.messaging = messaging
        self.verified = verified
        self.backpack = backpack
        self.itermConnection = itermConnection
        self.checkIterm = checkIterm
        self.operatorSettings = operatorSettings ?? agents.operatorSettings()
        self.integrations = integrations
            ?? IntegrationSettingsModel(jira: jiraConfig, gitLab: gitLabConfig, gitHub: gitHubConfig, defaults: preferences.defaults,
                                        prepared: preparedIntegrations, prompter: prompter, record: testRecord)
        self.preferences = preferences
        self.setMatchItermBackground = setMatchItermBackground
        self.setInterfaceSize = setInterfaceSize
        matchItermBackground = preferences.matchItermBackground
        badgeDetails = preferences.badgeDetails
    }

    /// Whether anything entered here is not what is saved, also what Save would refuse for now. Something put back as it
    /// was is no difference, and neither is what Save would add by itself.
    var differs: Bool {
        pickedSize != nil || matchItermBackground != preferences.matchItermBackground || badgeDetails != preferences.badgeDetails
            || !harnessModel.picks.isEmpty || operatorSettings.differs || integrations.differs
    }

    // -- while it is open --------------------------------------------------------------
    /// Checks and reads everything the tabs show, once: iTerm2, each saved service, every harness, the Mac and the
    /// Operator's profile, side by side, so a slow one holds none of the others up. A result is only true for the moment
    /// it was taken, so every opening checks again; coming back from behind another pane does not. The delivery check's
    /// file and the agents' versions are read again until it closes: a check run by hand, or by Run check, reaches its card.
    func start() {
        guard work.isEmpty else { return }
        integrations.testConfigured()
        itermTesting = true
        work = [
            Task { [weak self, checkIterm] in
                let found = await checkIterm()
                self?.itermEnvironment = found; self?.itermTesting = false
            },
            Task { [operatorSettings] in await operatorSettings.loadIfNeeded() },
            Task { [harnessModel] in await harnessModel.load() },
            Task { [backpack] in await backpack.refreshSetup() },
            Task { [messaging] in await messaging.watch() },
        ]
    }

    /// It closed. What was not saved goes: the sidebar's size back to what it was, and the agents' picks, which their model
    /// outlives this one with.
    func stop() {
        work.forEach { $0.cancel() }
        if let pickedSize { setInterfaceSize(pickedSize.before) }
        pickedSize = nil
        harnessModel.dropPicks()
    }

    /// Asked for again: on the tab, or at the agent's card, asked for. With neither, as ⌘, asks, it stays where it is.
    func ask(tab: SettingsTab?, card: AgentKind?) {
        guard let tab = card == nil ? tab : .agents else { return }
        select(tab)
        self.card = card
    }

    /// A tab picked by the bar or its key; what stopped the last Save was about the tab left behind.
    func select(_ item: SettingsTab) {
        tab = item
        refusal = nil
        while closeList() {}
    }

    /// Closes the open agent picker or Instructions' `/` popup, one per call, and says whether there was one.
    func closeList() -> Bool {
        if openPicker != nil { openPicker = nil; return true }
        guard operatorSettings.completions.isOpen else { return false }
        operatorSettings.completions.close()
        return true
    }

    // -- the sidebar's size -------------------------------------------------------------
    /// While nothing is picked here it follows the View menu's zoom.
    var interfaceSize: InterfaceSize { pickedSize?.now ?? preferences.interfaceSize }

    /// The one preference applied before Save: the sidebar stands beside the pane, so the size shows there as it is picked.
    func pickInterfaceSize(_ size: InterfaceSize) {
        let before = pickedSize?.before ?? preferences.interfaceSize
        pickedSize = size == before ? nil : (size, before)
        setInterfaceSize(size)
    }

    // -- saving -------------------------------------------------------------------------
    /// Validates integrations before committing the agents' defaults and the Operator's profile,
    /// so a refused save changes nothing those read. The agents' defaults go first: a profile not
    /// saved yet follows Claude's default, and the Save that first writes it takes that default as
    /// this Save leaves it, not as it was when Settings opened.
    func save() -> Bool {
        if let failure = integrations.save() { select(.integrations); refusal = failure; return false }
        saveInterface()
        harnessModel.save()
        operatorSettings.save(confirmOracleOff: tab == .operator)
        return true
    }

    /// The Interface tab has nothing to validate, so it is stored and applied as it stands. The size already is.
    func saveInterface() {
        setMatchItermBackground(matchItermBackground)
        preferences.badgeDetails = badgeDetails
        pickedSize = nil
    }
}

import AppKit
import SwiftUI
import AiTermCore

/// What Settings opens on: the saved credentials, read from the Keychain once as it opens, and the tab, or the agent's
/// card on Agents, it was asked for at. Asked for again while it is open, it moves there.
@MainActor
@Observable
final class SettingsOpening {
    let integrations: IntegrationSettingsState
    let gitHub: GitHubConfig?
    private(set) var tab: SettingsTab?
    private(set) var agent: AgentKind?
    /// How many times it was asked for: the same tab asked for twice is two requests.
    private(set) var asks = 1

    init(integrations: IntegrationSettingsState = .empty, gitHub: GitHubConfig? = nil, tab: SettingsTab? = nil, agent: AgentKind? = nil) {
        self.integrations = integrations; self.gitHub = gitHub
        self.tab = agent == nil ? tab : .agents; self.agent = agent
    }

    /// With neither, as ⌘, asks, it stays where it is.
    func ask(tab: SettingsTab?, agent: AgentKind?) {
        self.tab = agent == nil ? tab : .agents; self.agent = agent
        asks += 1
    }
}

/// Settings' window. Closing it is Cancel: the sidebar's size goes back to what it was and nothing is saved.
@MainActor
final class SettingsWindow {
    let form: FormWindow
    private let controller: AppController

    init(controller: AppController, makeWindow: @escaping @MainActor () -> NSWindow = FormWindow.standardWindow) {
        self.controller = controller
        form = FormWindow(title: "Settings", makeWindow: makeWindow, closed: { [weak controller] in controller?.sheets.settingsClosed() })
        controller.sheets.showSettings = { [weak self] in self?.show($0) }
    }

    private func show(_ opening: SettingsOpening) {
        guard !form.isOpen else { return form.bringForward() }
        let controller = self.controller, integrations = opening.integrations
        let settings = SettingsView(jiraConfig: integrations.jira.config, gitLabConfig: integrations.gitLab.config, gitHubConfig: opening.gitHub,
                                    preparedIntegrations: integrations,
                                    harnessModel: controller.agents.harnessSettingsModel(),
                                    agents: controller.agents,
                                    messaging: controller.messaging,
                                    itermConnection: { controller.helper.itermConnection },
                                    checkIterm: controller.helper.checkIterm,
                                    preferences: controller.preferences,
                                    setMatchItermBackground: { controller.helper.setMatchItermBackground($0) },
                                    setInterfaceSize: { controller.tiling.setInterfaceSize($0) },
                                    opening: opening,
                                    prompter: controller.prompter,
                                    backpack: controller.backpack)
        form.open(settings, cancel: settings.cancel)
    }
}

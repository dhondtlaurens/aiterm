import SwiftUI
import AiTermUI
import AiTermCore
@testable import AiTerm

@MainActor
enum Orbit {
    static let remote = "https://github.com/orbit-example/orbit"
    // Keep the tilde literal in both project paths. The form checks for existing
    // worktrees under this path as the title changes. Never examine ~/code.
    static let project = Project(id: UUID(), name: "orbit", path: "~/code/orbit",
        provider: .github, remoteUrl: remote, addedAt: Snapshots.clock.now, collapsed: false)
    static let title = "Add moon phases"
    static let prompt = "Draw the Moon in ASCII. Let me choose the phase."
    static let size = CGSize(width: Pane.column + 2 * Space.margin, height: 560)

    static let launch: TaskDraft = {
        var draft = TaskDraft(ticket: nil, baseBranch: "main", agent: .claude, model: "opus", reasoning: "high")
        draft.setTitle(title)
        draft.promptText = prompt
        return draft
    }()

    static func taskSheet(step: Int, agent: AgentKind = .claude, name: String = title, prompt: String = prompt) -> NewTaskSheet {
        let catalog: @Sendable (AgentKind) -> [AgentModel] = { agent in
            let names = agent == .codex ? ["gpt-5.6", "gpt-5.5"] : ["Opus", "Sonnet", "Haiku"]
            return names.map { AgentModel(id: $0.lowercased(), label: $0, detail: nil,
                                          efforts: ["low", "medium", "high"], defaultEffort: "high") }
        }
        var draft = launch
        draft.agent = agent
        draft.model = catalog(agent)[0].id
        draft.setTitle(name)
        draft.promptText = prompt
        let context = CreationContext(home: Fixture.home, catalogue: catalog, initialCatalogue: catalog(agent),
                                      defaults: Fixture.defaults, git: Fixture.git)
        let model = TaskCreationModel(project: project, draft: draft, context: context, searchIssues: { _ in [] }, createTask: { _ in })
        return NewTaskSheet(model: model).seeded(step: step)
    }
}

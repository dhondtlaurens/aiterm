import SwiftUI
import AiTermUI
import AiTermCore
@testable import AiTerm

/// The PR, Signal editor's match and Operator's approval describe the same
/// work. The URLs are inert. The query and the decision never leave this set.
@MainActor
enum Review {
    static let pane = box(0, 0, 1008, 666)
    static let wide = Camera(pane.midX, pane.midY, 1260)
    static let dock = StackDock(pane.width)
    static let title = "Southern skies"
    static let number = 42
    static let branch = "feat/southern-skies"
    static let question = "Should the southern view rotate or mirror the Moon?"
    static let proposal = "Rotate it 180°. Keep the same phase."
    static let task = Orbit.newTask(Orbit.project, title, branch, .codex, review: number)
    static let identity = ItemRef.request(remote: Orbit.remote, number: number)
    static let now = Snapshots.clock.now
    static let session = OperatorSession(createdAt: now)
    static let rule = Signal(name: "Review requests", createdAt: now,
        start: .init(source: .gitHub, description: "Pull requests waiting for my review, no drafts",
                     query: "is:pr is:open user-review-requested:@me draft:false"),
        done: .init(source: .operator, description: "All eight phases pass in both hemispheres.", query: ""),
        work: .init(prompt: "Review the change. Check all eight phases."),
        agents: [.init(agent: .claude, model: "opus", reasoning: "high"),
                 .init(agent: .codex, model: "gpt-5.6", reasoning: "high")],
        finish: .init(then: .keep))

    enum Query { case ready, writing, matched }

    static func sheet(step: Int, name: String = rule.name, query: Query = .matched,
                      description: String = rule.start.description, compact: Bool = false) -> some View {
        let request = MergeRequest(iid: number, title: title, sourceBranch: branch, targetBranch: "main",
                                   author: "sam", state: "opened", draft: false,
                                   url: Orbit.remote + "/pull/\(number)", description: "Show the sky south of the equator.")
        let read = SignalRead(items: [SignalItem(item: identity, title: title, description: request.description,
                                                mergeRequest: request)], complete: true, accountUser: "alex")
        let models = Dictionary(uniqueKeysWithValues: rule.agents.map { choice in
            (choice.agent, [AgentModel(id: choice.model, label: choice.agent == .claude ? "Opus" : choice.model,
                                       detail: nil, efforts: ["low", "medium", "high"], defaultEffort: "high")])
        })
        let defaults = Dictionary(uniqueKeysWithValues: rule.agents.map { ($0.agent, $0) })
        let model = SignalModel(projects: [Orbit.project], context: SignalContext(models: models, defaults: defaults),
                                at: now, preview: { _ in read }, save: { _ in })
        model.name = name
        model.start = rule.start
        model.doneKind = .operatorDecides
        model.done = rule.done
        model.prompt = rule.work.prompt
        model.then = rule.finish.then
        if query == .matched {
            try! model.received(preview: read)
            model.seed(writing: QueryWriting(written: true), start: true)
            precondition(model.startCount == 1)
        } else {
            model.start.description = description
            model.start.query = ""
            model.seed(writing: QueryWriting(busy: query == .writing), start: true)
        }
        return SignalSheet(model: model).seeded(step: step).surface(.sheet)
            .frame(width: compact ? 636 : pane.width, height: compact ? 532 : pane.height)
    }

    static var worker: TaskItem {
        let stage = SignalStage(signal: rule.id, item: identity, matchedAt: now, configuration: rule)
        var record = SignalTask(current: stage, startedAt: now)
        record.phase = .working
        var item = task
        item.signalTask = record
        return item
    }

    /// The app requires a loaded workspace for decisions. As in its decision
    /// snapshots, give it one in a fresh temporary directory for this shot.
    static func decision(approved: Bool) -> OperatorUserDecisions {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = StateStore(url: folder.appendingPathComponent("state.json"))
        defer { try? FileManager.default.removeItem(at: folder) }
        var state = AppState.empty
        state.append(project: Orbit.project)
        state.signals = [rule]
        state.tasks = [worker]
        state.operatorSession = session
        try! file.save(state)
        let workspace = WorkspaceStore(file: file)
        try! workspace.load()
        let binding = task.windowId!
        let decisions = OperatorUserDecisions(workspace: workspace, now: { now }, workerBinding: { _, _ in binding })
        let input = QuestionRounds.Question(session: "review", tab: "main", text: question, message: question)
        let reply = OperatorUserDecisions.Candidate.worker(task: worker, question: input, binding: binding,
            proposal: proposal, reason: "The Oracle referred this reply to you. Review it before the worker continues.")
        let pending = try! decisions.check(reply)
        let id = pending.decision.id
        decisions.selected = id
        if approved { decisions.presentation(for: id)?.respond(.approve) }
        precondition(decisions.available.contains(id) == approved)
        return decisions
    }
}

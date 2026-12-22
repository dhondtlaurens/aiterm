import SwiftUI
import AiTermCore
import AiTermUI

/// Signal → Starts when → Agents → Prompt → Done when, in a pane. What a trigger finds now, a schedule's next runs and
/// what the signal will do stand in its right panel.
struct SignalSheet: View {
    @Bindable var model: SignalModel
    /// The agent whose picker is open: one at a time.
    @State private var openAgent: UUID?
    init(model: SignalModel) { self.model = model }

    var body: some View {
        SteppedPane(title: model.title, steps: steps, step: $model.step, createLabel: model.createLabel, creating: model.starting,
                    create: model.create) {
            // What is saved is what was there when Save was pressed: nothing typed meanwhile is lost.
            content.disabled(model.starting)
        } following: {
            switch model.step {
            case SignalModel.startStep:
                if model.isScheduled { SignalNextRuns(model: model) } else { SignalMatchPreview(model: model) }
            default: CreationClosingBlock { SignalDoneSummary(model: model) }
            }
        } notices: {
            if let error = model.error { Notice(title: error) }
            switch model.readiness(AgentCommand.workerAgents.filter { agent in model.agents.contains { $0.agent == agent } }, model.step == SignalModel.agentsStep) {
            case .checking: Notice(title: SignalReadiness.checkingTitle)
            case .notReady(let lines): Notice(title: SignalReadiness.title, description: lines.joined(separator: "\n"))
            case .ready: EmptyView()
            }
        }
        .task(id: model.startKey) {
            // A form come back to shows what it had read.
            guard !model.isPreviewCurrent else { return }
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            await model.loadPreview()
        }
        .task(id: model.promptAgent) { await model.loadCompletions() }
        .task { await model.checkReadiness() }
    }

    private var steps: [Step] {
        let marks: [StackMark] = [.sign(.signal), model.start.source.stackMark,
                                  model.isProject ? .agent((model.agentRows.first?.choice.agent ?? .defaultAgent).session) : .sign(.agents),
                                  .sign(.prompt), .sign(.done)]
        return model.stepNames.enumerated().map { index, name in
            let number = index + 1
            return Step(name: name, canAdvance: model.canAdvance(step: number), whyNot: whyNot(number), closeList: { closeList(number) },
                        picked: picked(number), mark: marks[index],
                        hasFollowing: number == SignalModel.startStep || number == SignalModel.doneStep, fills: number == SignalModel.promptStep)
        }
    }

    /// Each step closes its own list first: a query's or the prompt's completions, or the open picker.
    private func closeList(_ step: Int) -> Bool {
        let popup: PromptCompletions
        switch step {
        case SignalModel.agentsStep:
            guard openAgent != nil else { return false }
            openAgent = nil; return true
        case SignalModel.startStep: popup = model.startCompletions
        case SignalModel.promptStep: popup = model.completions
        case SignalModel.doneStep: popup = model.doneCompletions
        default: return false
        }
        guard popup.isOpen else { return false }
        popup.close(); return true
    }

    private func whyNot(_ step: Int) -> String? {
        if step > SignalModel.startStep, model.scheduleProjectIsGone { return "Its project was removed. Choose another under Starts when." }
        guard step == SignalModel.agentsStep else { return nil }
        // An agent's own trouble is said under its field.
        let reason = model.agentsWhyNot
        return model.agentRows.contains { model.context.worker($0.choice.agent)?.help == reason } ? nil : reason
    }

    /// What was chosen in a step, under its name once it is done.
    private func picked(_ step: Int) -> String? {
        switch step {
        case SignalModel.nameStep: return model.typedName
        case SignalModel.startStep:
            if model.isScheduled { return [model.start.query, model.scheduleProject?.name].compactMap { $0 }.joined(separator: " · ") }
            return model.start.source.label + (model.startCount.map { " · \($0) \($0 == 1 ? "matches" : "match") now" } ?? "")
        case SignalModel.agentsStep:
            guard model.isProject else { return model.agents.count == 1 ? "1 agent" : "\(model.agents.count) agents" }
            return model.agentRows.first.map { row in [row.choice.agent.displayName, picker(row).choice].joined(separator: " · ") }
        case SignalModel.promptStep:
            return model.prompt.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").first.map(String.init)
        default: return nil
        }
    }

    /// The most a sentence that opens a form runs across: past it, a line is hard to follow.
    private static let introWidth: CGFloat = 680

    @ViewBuilder private var content: some View {
        switch model.step {
        case SignalModel.nameStep:
            FormRows {
                intro.font(Typography.body).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: Self.introWidth, alignment: .leading)
                FormRow("Name") {
                    Input(placeholder: "Name the signal", text: $model.name)
                    // Signals are listed in their section's signals; neither kind has a heading of its own.
                    HelpText(model.isProject ? "Its tasks start in their projects." : "Listed in the Operator’s signals.")
                }
            }
        case SignalModel.startStep: FormRows { SignalTriggerStep(model: model, start: true) }
        case SignalModel.agentsStep:
            if model.isProject { projectAgent } else { FormRows { agents } }
        case SignalModel.promptStep:
            // A run has no ticket or merge request to describe.
            FilledPrompt(label: "Prompt", hint: "Start to end, including how the work is checked. Type / for skills.") {
                PromptField(text: $model.prompt, agent: model.promptAgent ?? .operatorAgent, completions: model.completions,
                            placeholder: model.isScheduled ? "Describe what \(worker) does on each run."
                                : "Describe what \(worker) does with each \(model.start.source == .jira ? "ticket" : "merge request").")
            } extras: {
                if model.isScheduled { EmptyView() }
                else if model.start.source == .jira { ticketToggle; requestToggle }
                else { requestToggle; ticketToggle }
            }
        default: FormRows { SignalDoneStep(model: model) }
        }
    }

    private var intro: Text {
        if model.isProject {
            let heading = Text("A project signal starts tasks for you. ").fontWeight(.semibold).foregroundStyle(Palette.text)
            return Text("\(heading)It starts on an item a query finds in Jira, GitLab or GitHub, or on a schedule, and its agent takes your prompt in the item’s project. It is done when a query matches, or when you decide.")
        }
        let heading = Text("A signal starts tasks for you. ").fontWeight(.semibold).foregroundStyle(Palette.text)
        return Text("\(heading)It starts on an item a query finds in Jira, GitLab or GitHub, or on a schedule. It is done when a query matches, or when the Operator decides.")
    }

    /// Who takes the prompt: the Operator's worker, or a project signal's agent.
    private var worker: String { model.isProject ? "the agent" : "the worker" }
    private var ticketToggle: some View {
        CheckRow("Add the ticket’s description", isOn: $model.ticketDescription,
                 help: model.start.source == .jira ? "It goes to \(worker) under your prompt." : "When it has one, under the merge request’s.")
    }
    private var requestToggle: some View {
        CheckRow("Add the merge request’s description", isOn: $model.requestDescription,
                 help: model.start.source == .jira ? "When the task has one, for its later stages." : "It goes to \(worker) under your prompt.")
    }

    // -- the agents ---------------------------------------------------------------------
    /// The agent, model and reasoning combinations the Operator picks from, each behind its field. With no agent
    /// installed there is nothing to add.
    private var agents: some View {
        let rows = model.agentRows
        let used = AgentCommand.workerAgents.filter { agent in rows.contains { $0.choice.agent == agent } }
        let switching = AgentKind.weeklySwitchAgents.map(\.harness.shortName).joined(separator: " and ")
        let add: (() -> Void)? = model.offeredAgents.isEmpty ? nil : { model.addAgent() }
        return EditableList(label: "Agents", addLabel: "Add Agent", items: rows, add: add, removeHelp: removeHelp, remove: remove) { row in
            AgentField(picker: picker(row), isOpen: isOpen(row.id))
        } notes: {
            ForEach(used.compactMap { model.context.worker($0)?.help }, id: \.self) { HelpText($0, tone: .warning) }
            HelpText("The Operator picks a row for each task. On fallback, AiTerm can switch between \(switching) at 80% weekly usage.")
        }
    }

    private func removeHelp(_ row: AgentChoiceRow) -> String {
        "Remove \(row.choice.agent.displayName) · \(picker(row).choice)"
    }

    private func remove(_ row: AgentChoiceRow) {
        if openAgent == row.id { openAgent = nil }
        model.removeAgent(row.id)
    }

    private func isOpen(_ id: UUID) -> Binding<Bool> {
        Binding(get: { openAgent == id }, set: { open in
            if open { openAgent = id } else if openAgent == id { openAgent = nil }
        })
    }

    /// A project signal's one agent, as New Task chooses it: its first row, the agents installed and their models.
    @ViewBuilder private var projectAgent: some View {
        if let row = model.agentRows.first { picker(row) }
        else {
            // None installed: the picker says so.
            AgentPicker(agents: [], agent: nil, models: [], model: "", reasoning: .constant(nil), selectAgent: { _ in }, selectModel: { _ in })
        }
    }

    private func picker(_ row: AgentChoiceRow) -> AgentPicker {
        let choice = row.choice, id = row.id, worker = model.context.worker(choice.agent), models = model.models(for: choice.agent)
        let unverified = worker?.unverified == true, listed = !models.isEmpty || !choice.model.isEmpty
        let gone = !unverified && worker != nil && !choice.model.isEmpty && !models.contains { $0.id == choice.model }
        return AgentPicker(agents: model.offeredAgents, agent: model.offeredAgents.isEmpty && model.isProject ? nil : choice.agent,
                           models: models, model: choice.model,
                           reasoning: Binding(get: { choice.reasoning }, set: { model.setReasoning($0, of: id) }), unverified: unverified,
                           noModels: AgentPicker.modelPlaceholder(agent: choice.agent, catalogueLoaded: worker?.reading != nil,
                                                                  failure: unverified ? worker?.help : nil),
                           warning: listed ? (unverified ? worker?.help : gone ? AgentPicker.unavailableHelp : nil) : nil,
                           selectAgent: { model.setAgent($0, of: id) }, selectModel: { model.setModel($0, of: id) })
    }
}

#if DEBUG
extension SignalSheet {
    /// On `step`; `picking` opens the picker of that agent, counted from 0.
    func seeded(step: Int, picking: Int? = nil) -> Self {
        model.step = step
        var sheet = self
        sheet._openAgent = State(initialValue: picking.map { model.agentRows[$0].id })
        return sheet
    }
}
#endif

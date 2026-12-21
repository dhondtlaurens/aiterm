import SwiftUI
import AiTermUI
import AiTermCore

/// New Task's three steps: Task, Agent, Prompt. The first holds everything about where the task
/// comes from and where it lives — an optional ticket, its name, its branch and base — so a new
/// task opens on its name, not on a ticket search.
struct NewTaskSheet: View {
    @Bindable var model: TaskCreationModel
    @State private var ticketsOpen = false
    @State private var branchOpen = false
    @State private var baseOpen = false
    init(model: TaskCreationModel) { self.model = model }
    var body: some View {
        SteppedSheet(title: "New task in \(model.project.name)", height: Sheet.creationHeight, steps: steps, step: $model.step,
                     createLabel: model.createLabel, creating: model.creating, create: model.create) {
            content
        } notices: {
            CreationNotices(error: model.error,
                            creating: model.creating, recoverAndCreate: model.recoverAndCreate)
        } closing: {
            CreationSummary(model: model, destination: model.step == TaskCreation.lastStep ? model.destination : nil)
        }
        .creationLoads(model)
        .task { await model.loadCheckouts() }
    }
    /// Leaving the Task step closes its ticket and branch lists; the Prompt step's list is the completion popup.
    private var steps: [Step] {
        let canChange = model.canChangeWorkspace()
        let completions = model.completions
        return [
            Step(name: TaskCreation.stepNames[0], canAdvance: canChange && Self.canAdvance(step: 1, model: model), closeList: {
                if ticketsOpen { ticketsOpen = false; return true }
                if branchOpen { branchOpen = false; return true }
                if baseOpen { baseOpen = false; return true }
                return false
            }),
            Step(name: TaskCreation.stepNames[1], canAdvance: canChange && Self.canAdvance(step: TaskCreation.agentStep, model: model)),
            Step(name: TaskCreation.stepNames[2], canAdvance: canChange && Self.canAdvance(step: TaskCreation.promptStep, model: model), closeList: {
                guard completions.isOpen else { return false }
                completions.close(); return true
            }),
        ]
    }
    @ViewBuilder private var content: some View {
        switch model.step {
        case 1: NewTaskFirstStep(model: model, ticketsOpen: $ticketsOpen, branchOpen: $branchOpen, baseOpen: $baseOpen)
        case TaskCreation.agentStep: AgentStep(model: model)
        default:
            PromptStep(text: $model.promptText, agent: model.draft.agent, completions: model.completions) {
                if model.draft.ticket?.description?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                    DescriptionToggle("Add the ticket’s description", isOn: $model.draft.appendTicket,
                                      help: "It goes to the agent under your prompt.")
                }
            }
            // A create takes the prompt as it was submitted, from this last step: it takes no typing until the answer,
            // so nothing typed meanwhile is lost — a draft left and come back to while its create runs included.
            .disabled(model.creating)
            // In a task that has the branch, the agent runs in its worktree: its skills are that checkout's.
            .task(id: model.owningTask?.worktreePath) { await model.loadSkills(existingWorktree: model.owningTask?.worktreePath) }
        }
    }
    /// Every step needs a branch, which the first step asks for, and a name and a base unless the
    /// branch is a task's, which keeps its own; the agent's step and the prompt's after it need an
    /// agent that can run too.
    static func canAdvance(step: Int, model: TaskCreationModel) -> Bool {
        guard !model.creating else { return false }
        let owned = model.owningTask != nil
        guard owned || TaskCreator.isNamed(model.draft.title),
              !model.draft.workingBranch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              owned || !model.draft.baseBranch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return step < TaskCreation.agentStep || model.agentIsReady
    }
}

#if DEBUG
extension NewTaskSheet {
    func seeded(step: Int, ticketsOpen: Bool = false, branchOpen: Bool = false, baseOpen: Bool = false) -> Self {
        model.step = step
        var sheet = self; sheet._ticketsOpen = State(initialValue: ticketsOpen)
        sheet._branchOpen = State(initialValue: branchOpen); sheet._baseOpen = State(initialValue: baseOpen); return sheet
    }
}
#endif

/// The Task step: the ticket, which fills in the name (and a new branch), then the name, the New /
/// Existing switch over the branch beside its base, and the worktree's copied files. A branch a task
/// already has checked out opens in that task: its name and base are shown, disabled, as its own.
struct NewTaskFirstStep: View {
    @Bindable var model: TaskCreationModel
    @Binding var ticketsOpen: Bool
    @Binding var branchOpen: Bool
    @Binding var baseOpen: Bool
    /// The base-branch field’s column: room for `main`, `develop` or a short release branch in
    /// monospace, the rest of the row left to the branch.
    private static let baseBranchWidth: CGFloat = 190
    private var existing: Bool { model.draft.branchSource == .existing }
    var body: some View {
        let owner = model.owningTask
        FrontToBackStack(spacing: Space.block) {
            FormField("Ticket (optional)") {
                TicketPickerField(placeholder: model.ticketPlaceholder,
                                  query: Binding(get: { model.query }, set: { model.setQuery($0) }),
                                  open: $ticketsOpen, items: model.results, selection: model.draft.ticket,
                                  onPick: { model.cancelSearch(); model.draft.apply(ticket: $0) },
                                  onClear: { model.draft.apply(ticket: nil); model.reopenSearch(); ticketsOpen = true })
                if let error = model.searchError { HelpText(error, tone: .warning) }
                else if model.draft.ticket == nil || owner != nil { HelpText(Self.ticketHelp(existing: existing, owner: owner)) }
            }
            FormField("Name") {
                if let owner {
                    // `Input` draws no disabled state of its own: the system's one fade says it.
                    Input(placeholder: "Describe the task", text: .constant(owner.title)).disabled(true).opacity(Opacity.disabled)
                } else {
                    Input(placeholder: "Describe the task", text: Binding(get: { model.draft.title }, set: { model.draft.setTitle($0) }))
                }
                HelpText(Self.nameHelp(existing: existing, owner: owner))
            }
            FormField("Branch") {
                SegmentedControl(values: [TaskDraft.BranchSource.new, .existing], selection: $model.draft.branchSource) { source, _ in
                    Text(source == .new ? "New" : "Existing")
                }
            }
            HStack(alignment: .top, spacing: Space.gap) {
                if existing {
                    FormField("Existing branch") {
                        BranchInput(text: Binding(get: { model.draft.existingBranch }, set: { model.draft.existingBranch = $0 }),
                                    open: $branchOpen, choices: model.filteredBranches(query: model.draft.existingBranch))
                        if let owner { HelpText("“\(owner.title)” has it checked out: the agent opens as a new tab in that task.") }
                        else if model.branchesLoaded, !model.draft.existingBranch.isEmpty, !model.branches.contains(model.draft.existingBranch) {
                            HelpText("That branch doesn’t exist in this repository.", tone: .warning)
                        } else { HelpText("Here or on origin. AiTerm checks it out in a worktree of its own.") }
                    }
                } else {
                    FormField("New branch") {
                        Input(placeholder: "feat/my-task", text: Binding(get: { model.draft.branch }, set: { model.draft.setFullBranch($0) }), monospaced: true)
                        HelpText("Made for this task, in its own worktree.")
                    }
                }
                FormField("Base branch") {
                    if let owner {
                        BranchInput(placeholder: "main", text: .constant(owner.baseBranch), open: .constant(false), choices: [])
                            .disabled(true).opacity(Opacity.disabled)
                        HelpText("The task’s own.")
                    } else {
                        BranchInput(placeholder: "main", text: Binding(get: { model.draft.baseBranch }, set: {
                            model.draft.baseBranch = $0; model.branchQuery = $0
                        }), open: $baseOpen, choices: model.branchMatches)
                        if model.branchesLoaded, !model.draft.baseBranch.isEmpty, !model.branches.contains(model.draft.baseBranch) {
                            HelpText("That branch doesn’t exist in this repository.", tone: .warning)
                        } else { HelpText(existing ? "What it merges into." : "The branch it starts from.") }
                    }
                }.frame(width: Self.baseBranchWidth)
            }
            if owner == nil, !model.worktreeIncludes.isEmpty { WorktreeIncludeToggle(files: model.worktreeIncludes, isOn: $model.draft.copiesWorktreeInclude) }
        }
    }

    static func ticketHelp(existing: Bool, owner: TaskItem?) -> String {
        if owner != nil { return "It goes to the agent with your prompt." }
        return existing ? "A ticket fills in the name." : "A ticket fills in the name and branch."
    }

    static func nameHelp(existing: Bool, owner: TaskItem?) -> String {
        if owner != nil { return "The task keeps its name; the tab is titled with the branch." }
        return existing ? "Its name in the sidebar." : "Its name in the sidebar. The branch follows until you change it."
    }
}

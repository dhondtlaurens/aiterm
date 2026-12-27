import SwiftUI
import AiTermUI
import AiTermCore

/// New Task's three steps, in a pane: Task, Agent, Prompt. The first holds everything about where the task
/// comes from and where it lives — an optional ticket, its name, its branch and base — so a new
/// task opens on its name, not on a ticket search.
struct NewTaskSheet: View {
    @Bindable var model: TaskCreationModel
    /// The Task step's open list: one at a time, so opening one closes another.
    @State private var openList: NewTaskList?
    init(model: TaskCreationModel) { self.model = model }
    var body: some View {
        SteppedPane(title: "New task", place: model.project.name, steps: steps, step: $model.step,
                    createLabel: model.createLabel, creating: model.creating, fix: model.fix, create: model.create) {
            content
        } following: {
            PaneSummary { CreationSummary(model: model, destination: model.destination) }
        } notices: {
            CreationNotices(error: model.error)
            if let identity = model.identity {
                IdentityFields(entry: Binding(get: { model.identity ?? identity }, set: { model.fill($0) }))
            }
        }
        .creationLoads(model)
        .task { await model.loadCheckouts() }
    }
    /// Leaving the Task step closes its open list; the Prompt step's list is the completion popup.
    private var steps: [Step] {
        let canChange = model.canChangeWorkspace()
        let completions = model.completions
        return [
            Step(name: TaskCreation.stepNames[0], canAdvance: canChange && Self.canAdvance(step: 1, model: model), closeList: {
                guard openList != nil else { return false }
                openList = nil; return true
            }, picked: model.typedName, mark: .sign(.branch)),
            Step(name: TaskCreation.stepNames[1], canAdvance: canChange && Self.canAdvance(step: TaskCreation.agentStep, model: model),
                 picked: model.runs, mark: .agent(model.draft.agent.session)),
            Step(name: TaskCreation.stepNames[2], canAdvance: canChange && Self.canAdvance(step: TaskCreation.lastStep, model: model), closeList: {
                guard completions.isOpen else { return false }
                completions.close(); return true
            }, mark: .sign(.prompt), hasFollowing: true, fills: true),
        ]
    }
    @ViewBuilder private var content: some View {
        switch model.step {
        case 1: NewTaskFirstStep(model: model, openList: $openList)
        case TaskCreation.agentStep: AgentPicker(model: model)
        default:
            CreationPromptStep(model: model, owner: model.owningTask) {
                if hasText(model.draft.ticket?.description) {
                    CheckRow("Add the ticket’s description", isOn: $model.draft.appendTicket, help: "It goes to the agent under your prompt.")
                }
            }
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

/// The Task step's lists.
enum NewTaskList { case tickets, branch, base }

extension Binding {
    /// Whether `list`, one of a step's several, is the open one: opening it closes the others, and closing it leaves an
    /// open other alone.
    func isOpen<List: Equatable & Sendable>(_ list: List) -> Binding<Bool> where Value == List? {
        Binding<Bool>(get: { wrappedValue == list }, set: { open in
            if open { wrappedValue = list } else if wrappedValue == list { wrappedValue = nil }
        })
    }
}

#if DEBUG
extension NewTaskSheet {
    func seeded(step: Int, open: NewTaskList? = nil) -> Self {
        model.step = step
        var sheet = self; sheet._openList = State(initialValue: open); return sheet
    }
}
#endif

/// The Task step: the ticket, which fills in the name (and a new branch), then the name, the New /
/// Existing switch over the branch beside its base, and the worktree's copied files. A branch a task
/// already has checked out opens in that task: its name and base are shown, disabled, as its own.
struct NewTaskFirstStep: View {
    @Bindable var model: TaskCreationModel
    @Binding var openList: NewTaskList?
    /// The base-branch field’s column: room for `main`, `develop` or a short release branch in
    /// monospace, the rest of the row left to the branch.
    private static let baseBranchWidth: CGFloat = 150
    private var existing: Bool { model.draft.branchSource == .existing }
    var body: some View {
        let owner = model.owningTask
        FormCard {
            FormRow("Ticket") {
                TicketPickerField(placeholder: model.ticketPlaceholder,
                                  query: Binding(get: { model.query }, set: { model.setQuery($0) }),
                                  open: $openList.isOpen(.tickets), items: model.results, selection: model.draft.ticket,
                                  onPick: { model.cancelSearch(); model.draft.apply(ticket: $0) },
                                  onClear: { model.draft.apply(ticket: nil); model.reopenSearch(); openList = .tickets })
                if let error = model.searchError { HelpText(error, tone: .warning) }
                else { HelpText(Self.ticketHelp(existing: existing, owner: owner)) }
            }
            FormRow("Name") {
                if let owner {
                    // `Input` draws no disabled state of its own: the system's one fade says it.
                    Input(placeholder: "Describe the task", text: .constant(owner.title)).disabled(true).opacity(Opacity.disabled)
                } else {
                    Input(placeholder: "Describe the task", text: Binding(get: { model.draft.title }, set: { model.draft.setTitle($0) }))
                }
                HelpText(Self.nameHelp(existing: existing, owner: owner))
            }
            FormRow("Branch") {
                SegmentedControl(values: [TaskDraft.BranchSource.new, .existing], selection: $model.draft.branchSource, fits: true) { source, _ in
                    Text(source == .new ? "New" : "Existing")
                }
                HStack(alignment: .top, spacing: Space.gap) {
                    branch(owner: owner)
                    // Where it comes from, or goes: said between the two fields rather than over the second.
                    Text(existing ? "into" : "from").font(Typography.body).foregroundStyle(Palette.muted)
                        .fixedSize().frame(height: Size.control)
                    base(owner: owner).frame(width: Self.baseBranchWidth)
                }
            }
            if owner == nil, !model.worktreeIncludes.isEmpty {
                WorktreeFilesRow(files: model.worktreeIncludes, isOn: $model.draft.copiesWorktreeInclude)
            }
        }
    }

    private func branch(owner: TaskItem?) -> some View {
        VStack(alignment: .leading, spacing: Space.snug) {
            if existing {
                BranchInput(text: Binding(get: { model.draft.existingBranch }, set: { model.draft.existingBranch = $0 }),
                            open: $openList.isOpen(.branch), choices: model.filteredBranches(query: model.draft.existingBranch))
                    .accessibilityLabel("Existing branch")
                if let owner { HelpText("“\(owner.title)” has it checked out: the agent opens as a new tab in that task.") }
                else if model.branchesLoaded, !model.draft.existingBranch.isEmpty, !model.branches.contains(model.draft.existingBranch) {
                    HelpText("That branch doesn’t exist in this repository.", tone: .warning)
                } else { HelpText("Here or on origin. AiTerm checks it out in a worktree of its own.") }
            } else {
                Input(placeholder: "feat/my-task", text: Binding(get: { model.draft.branch }, set: { model.draft.setFullBranch($0) }), monospaced: true)
                    .accessibilityLabel("New branch")
                HelpText("Made for this task, in its own worktree.")
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func base(owner: TaskItem?) -> some View {
        VStack(alignment: .leading, spacing: Space.snug) {
            if let owner {
                BranchInput(placeholder: "main", text: .constant(owner.baseBranch), open: .constant(false), choices: [])
                    .disabled(true).opacity(Opacity.disabled).accessibilityLabel("Base branch")
                HelpText("The task’s own.")
            } else {
                BranchInput(placeholder: "main", text: Binding(get: { model.draft.baseBranch }, set: {
                    model.draft.baseBranch = $0; model.branchQuery = $0
                }), open: $openList.isOpen(.base), choices: model.branchMatches).accessibilityLabel("Base branch")
                if model.branchesLoaded, !model.draft.baseBranch.isEmpty, !model.branches.contains(model.draft.baseBranch) {
                    HelpText("That branch doesn’t exist in this repository.", tone: .warning)
                } else { HelpText(existing ? "What it merges into." : "The branch it starts from.") }
            }
        }
    }

    static func ticketHelp(existing: Bool, owner: TaskItem?) -> String {
        if owner != nil { return "Optional. It goes to the agent with your prompt." }
        return existing ? "Optional. A ticket fills in the name." : "Optional. A ticket fills in the name and branch."
    }

    static func nameHelp(existing: Bool, owner: TaskItem?) -> String {
        if owner != nil { return "The task keeps its name; the tab is titled with the branch." }
        return existing ? "Its name in the sidebar." : "Its name in the sidebar. The branch follows until you change it."
    }
}

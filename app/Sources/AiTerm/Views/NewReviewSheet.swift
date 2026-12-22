import SwiftUI
import AiTermUI
import AiTermCore

/// New Review's three steps, in a pane: Review, Agent, Prompt. The first holds where the review comes from and
/// what it checks out — the merge request, the ticket, the name and the branch — on one page, as New
/// Task's does.
struct NewReviewSheet: View {
    @Bindable var model: ReviewCreationModel
    /// The Review step's open list: one at a time, so opening one closes another.
    @State private var openList: NewReviewList?
    init(model: ReviewCreationModel) { self.model = model }
    var body: some View {
        SteppedPane(title: ReviewCreation.formName, place: model.project.name, steps: steps, step: $model.step,
                    createLabel: Self.createLabel(owner: model.owningTask), creating: model.creating, create: model.create) {
            content
        } following: {
            CreationClosingBlock {
                CreationSummary(model: model, destination: Self.destination(step: model.step, project: model.project, owner: model.owningTask,
                                                                            slug: model.worktreeSlug, branch: model.draft.branch))
            }
        } notices: {
            CreationNotices(error: model.error,
                            creating: model.creating, recoverAndCreate: model.recoverAndCreate)
        }
        .creationLoads(model)
        .task { await model.loadCheckouts() }
        .task { await model.openingTicketSearch() }
        .onChange(of: model.requestListOffers) { openList = .requests }
    }
    /// Leaving the Review step closes its open list; the Prompt step's list is the completion popup.
    private var steps: [Step] {
        let canChange = model.canChangeWorkspace()
        let completions = model.completions
        return [
            Step(name: ReviewCreation.stepNames[0], canAdvance: canChange && Self.canAdvance(step: 1, model: model), closeList: {
                guard openList != nil else { return false }
                openList = nil; return true
            }, picked: model.draft.mr.map { $0.reference + " · " + $0.title } ?? model.typedName, mark: .sign(.merge)),
            Step(name: ReviewCreation.stepNames[1], canAdvance: canChange && Self.canAdvance(step: ReviewCreation.agentStep, model: model),
                 picked: model.runs, mark: .agent(model.draft.agent.session)),
            Step(name: ReviewCreation.stepNames[2], canAdvance: canChange && Self.canAdvance(step: ReviewCreation.promptStep, model: model), closeList: {
                guard completions.isOpen else { return false }
                completions.close(); return true
            }, mark: .sign(.prompt), hasFollowing: true, fills: true),
        ]
    }
    @ViewBuilder private var content: some View {
        switch model.step {
        case 1: NewReviewFirstStep(model: model, openList: $openList)
        case ReviewCreation.agentStep: AgentPicker(model: model)
        default:
            CreationPromptStep(model: model, owner: model.owningTask) {
                if hasText(model.draft.mr?.description) {
                    CheckRow("Add the merge request’s description", isOn: $model.draft.appendRequest, help: "It goes to the agent under your prompt.")
                }
                if hasText(model.draft.ticket?.description) {
                    CheckRow("Add the ticket’s description", isOn: $model.draft.appendTicket, help: "When it has one, under the merge request’s.")
                }
            }
        }
    }
    /// What picking a merge request fills in: with a ticket, the review is already named after it.
    static func requestHelp(hasTicket: Bool) -> String {
        hasTicket ? "It fills in the branch." : "It fills in the name and branch."
    }
    /// Every step needs a name and a branch, which the first step asks for: a review derives neither.
    static func canAdvance(step: Int, title: String, branch: String, creating: Bool) -> Bool {
        !creating && TaskCreator.isNamed(title) && !branch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    static func canAdvance(step: Int, model: ReviewCreationModel) -> Bool {
        canAdvance(step: step, title: model.draft.title, branch: model.draft.branch, creating: model.creating)
            && (step < ReviewCreation.agentStep || model.agentIsReady)
    }
    static func destination(step: Int, project: Project, owner: TaskItem?, slug: @autoclosure () -> String, branch: String) -> Destination? {
        guard step == ReviewCreation.lastStep, !branch.isEmpty else { return nil }
        if let owner { return .existing(owner) }
        return .worktree(project: project, slug: slug(), branch: branch)
    }
    static func createLabel(owner: TaskItem?) -> String { owner.map { "Open in \($0.kindName)" } ?? "Create Review" }
    static func worktreeIncludes(_ files: [String], owner: TaskItem?) -> [String] { owner == nil ? files : [] }
}

/// The Review step's lists.
enum NewReviewList { case requests, tickets, branch }

#if DEBUG
extension NewReviewSheet {
    func seeded(step: Int, open: NewReviewList? = nil) -> Self {
        model.step = step
        var sheet = self; sheet._openList = State(initialValue: open); return sheet
    }
}
#endif

/// The Review step: the merge request and the ticket, which fill each other and the name and
/// branch, then the name, the branch to check out, and the worktree's copied files.
struct NewReviewFirstStep: View {
    @Bindable var model: ReviewCreationModel
    @Binding var openList: NewReviewList?
    var body: some View {
        FormRows {
            FormRow(model.codeHost.reviewField) {
                ChipsPicker(placeholder: model.codeHost.reviewPlaceholder, picks: model.draft.mr.map { [$0] } ?? [], open: $openList.isOpen(.requests),
                            matches: { _ in model.results }, mark: { .brand($0.host.brand) }, label: { $0.reference + " · " + $0.title },
                            row: { PickerResultRow(mark: .brand($0.host.brand), key: $0.reference, keyWidth: Size.pickerRequestKey, title: $0.title, detail: $0.lane) },
                            onPick: { model.pick($0) }, onRemove: { _ in model.clearPick(); model.reopenSearch(); openList = .requests },
                            query: Binding(get: { model.query }, set: { model.setQuery($0) }), selectionLimit: 1)
                if let error = model.pickRefusal ?? model.searchError { HelpText(error, tone: .warning) }
                else if let note = model.ticketLookupNote { HelpText(note) }
                else if model.draft.mr == nil { HelpText(NewReviewSheet.requestHelp(hasTicket: model.draft.ticket != nil)) }
            }
            FormRow("Ticket (optional)") {
                TicketPickerField(placeholder: model.ticketPlaceholder,
                                  query: Binding(get: { model.ticketQuery }, set: { model.setTicketQuery($0) }),
                                  open: $openList.isOpen(.tickets), items: model.ticketResults, selection: model.draft.ticket,
                                  onPick: { model.pickTicket($0) },
                                  onClear: { model.clearTicket(); model.reopenTicketSearch(); openList = .tickets })
                if let error = model.ticketSearchError { HelpText(error, tone: .warning) }
                else if model.draft.ticket == nil { HelpText("A ticket finds its merge request.") }
            }
            FormRow("Name") {
                Input(placeholder: "Describe the review", text: Binding(get: { model.draft.title }, set: { model.draft.setTitle($0) }))
            }
            FormRow("Branch") {
                BranchInput(text: Binding(get: { model.draft.branch }, set: { model.draft.setBranch($0); model.branchQuery = $0 }),
                            open: $openList.isOpen(.branch), choices: model.branchMatches)
                if model.branchesLoaded && !model.draft.branch.isEmpty && !model.branches.contains(model.draft.branch) {
                    HelpText("That branch doesn’t exist in this repository.", tone: .warning)
                } else { HelpText("An existing branch. AiTerm checks it out for the review.") }
            }
            let includes = NewReviewSheet.worktreeIncludes(model.worktreeIncludes, owner: model.owningTask)
            if !includes.isEmpty { WorktreeFilesRow(files: includes, isOn: $model.draft.copiesWorktreeInclude) }
        }
    }
}

import SwiftUI
import AiTermUI
import AiTermCore

/// Whether a description read off a ticket or request says anything.
func hasText(_ text: String?) -> Bool { text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }

/// The Prompt step of New Task and New Review: the editor, which takes the height that is left, and `extras`, what goes
/// to the agent with it.
struct CreationPromptStep<Kind: CreationKind, Extras: View>: View {
    @Bindable var model: CreationModel<Kind>
    /// The task that has the branch: the agent runs in its worktree, so its skills are that checkout's.
    let owner: TaskItem?
    @ViewBuilder let extras: () -> Extras

    var body: some View {
        FilledPrompt(label: "Prompt (optional)") {
            PromptField(text: $model.promptText, agent: model.draft.agent, completions: model.completions)
        } extras: { extras() }
        // A create takes the prompt as it was submitted, from this last step: it takes no typing until the answer, so
        // nothing typed meanwhile is lost, a draft left and come back to while its create runs included.
        .disabled(model.creating)
        .task(id: owner?.worktreePath) { await model.loadSkills(existingWorktree: owner?.worktreePath) }
    }
}

/// The row that offers to copy what `.worktreeinclude` selects into the new worktree; its tooltip names the files.
struct WorktreeFilesRow: View {
    let files: [String]
    @Binding var isOn: Bool
    /// The most files the tooltip names.
    static let namedInHelp = 12

    var body: some View {
        FormRow("Files") { CheckRow("Copy files listed in .worktreeinclude", isOn: $isOn, tooltip: Self.help(files)) }
    }

    /// The files, one a line; past `namedInHelp`, how many more.
    static func help(_ files: [String]) -> String {
        let named = files.prefix(namedInHelp).joined(separator: "\n")
        return files.count > namedInHelp ? named + "\nand \(files.count - namedInHelp) more" : named
    }
}

/// What New Task and New Review say will happen: where the window opens, when that is known, and the agent and model that
/// run in it.
struct CreationSummary<Kind: CreationKind>: View {
    let model: CreationModel<Kind>
    let destination: Destination?

    var body: some View {
        if let destination { DestinationLine(destination) }
        Text("Runs \(model.draft.agent.displayName) with \(model.models.first { $0.id == model.draft.model }?.label ?? model.draft.model).")
    }
}

/// New Task’s and New Review’s last failure, over the footer's buttons: a `Notice` with no actions, since its fix is a
/// button beside Cancel (`CreationFailure.fix`). It shows its reason, never the head of git's output: that is the command
/// line and git's narration. The reason is the form's own words for a refusal it knows, git's failure lines as one
/// sentence (`GitError.sentence`), or any other error's own; git's whole output is the tooltip.
struct CreationNotices: View {
    let error: CreationFailure?
    var body: some View { if let error { Notice(title: error.reason, help: error.detail) } }
}

extension CreationModel {
    /// The last failure's fix, and the create it stopped.
    var fix: FooterFix? {
        error?.recovery.map { recovery in FooterFix(title: recovery.title, help: recovery.help) { await self.recoverAndCreate() } }
    }
}

extension View {
    /// What New Task and New Review load as they open: the picker's first results, the agent's
    /// catalogue (again when the agent changes), the branches, the worktree's copied files and the
    /// project's files for the prompt's completions. A draft keeps its search while
    /// another row is chosen; only closing the draft stops it (`PaneForm.stop`).
    func creationLoads<Kind: CreationKind>(_ model: CreationModel<Kind>) -> some View {
        modifier(CreationLoads(model: model))
    }
}

private struct CreationLoads<Kind: CreationKind>: ViewModifier {
    let model: CreationModel<Kind>

    func body(content: Content) -> some View {
        content
            .task { await model.openingSearch() }
            .task(id: model.draft.agent) { await model.loadAgentCatalogue() }
            .task { await model.loadBranches() }
            .task { await model.loadWorktreeIncludes() }
            .task { await model.loadProjectFiles() }
    }
}

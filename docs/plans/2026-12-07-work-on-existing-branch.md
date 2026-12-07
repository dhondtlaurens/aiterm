# New Task on an existing branch

## Goal

New Task can start on a branch that already exists. A branch some task already has checked out
gets a new agent tab in that task, with no new row; any other existing branch, local or on origin,
gets a new task row with a worktree on it. Today New Task always runs `git worktree add -b`, so an
existing name fails at Create with git's own error.

## Approach

Mirror New Review's two paths and reuse its git preparation (`prepareReviewBranch`): fetch the
branch; fast-forward when behind origin, keep unpushed commits when ahead, refuse a diverged branch
(the existing rebase recovery) or one checked out elsewhere (the existing switch-folder recovery
when it is the project folder); a branch only on origin gets a local branch tracking it. The
worktree is task-named (`BranchNaming.worktreeSlug`) with the task lock reason, and the base is the
one the person picks, defaulting to the repository's default branch.

Decided while planning (design-system Proposals tab, 7 Dec 2026):

- Both paths, as New Review has them.
- A New / Existing `SegmentedControl` on its own row labelled Branch, directly above the branch
  pair, which is labelled New branch or Existing branch beside Base branch (proposal 1A). The step
  still opens on the ticket and the name.
- Existing offers the repository's branches through `BranchInput`, as New Review does.
- In Existing, a ticket fills in the name only, never the branch.
- When a task has the picked branch checked out (git's worktree listing, `checkoutOwner`), Name and
  Base stay in place, disabled, showing that task's own (proposal 2A); the ticket goes to the agent
  with the prompt and onto the row only when it has none; Create reads Open in Task; the
  destination is `Destination.existing(owner)`; the `.worktreeinclude` checkbox is hidden; the
  Prompt step's skill completions are read from the owner's worktree
  (`loadSkills(existingWorktree:)`), as New Review's are, so they match what the tab's agent sees.
- Copy as the proposal's Copy table: New branch help "Made for this task, in its own worktree.";
  Existing help "Here or on origin. AiTerm checks it out in a worktree of its own."; owner help
  "“<task>” has it checked out: the agent opens as a new tab in that task."; Base help in Existing
  "What it merges into."; Ticket help in Existing "A ticket fills in the name."

No saved-workspace change: `TaskItem` is unchanged and the draft is never saved. No Signal
contract changes.

## Files

- **modify** `app/Sources/AiTermCore/Tasks/TaskCreator.swift`: `TaskDraft` gains the New/Existing
  mode and its own existing-branch text (switching modes keeps the automatic new name); a create for
  an existing branch beside `create`.
- **modify** `app/Sources/AiTermCore/Git/Repository+Worktrees.swift`: `addReviewWorktree`'s
  preparation and checkout take the lock kind, so a task reuses them with the task lock.
- **modify** `app/Sources/AiTermCore/Tasks/TaskWorkflow.swift`: `create` dispatches on the mode;
  `reviewCommand` takes any `AgentDraft`.
- **modify** `app/Sources/AiTerm/TaskLauncher.swift`: `createTask` asks `checkoutOwner` in Existing;
  `openReview` becomes a shared open-in-owner used by both sheets.
- **modify** `app/Sources/AiTerm/TaskCreationModel.swift`, `app/Sources/AiTerm/SheetCoordinator.swift`:
  owner lookup and checkouts as the review model has them; the create label and destination.
- **modify** `app/Sources/AiTerm/Views/NewTaskSheet.swift`: the switch, labels, copy and the
  disabled owner state; `canAdvance` for Existing; skills loaded from the owner's worktree.
- **modify** `app/Sources/AiTerm/CreationModel.swift`: `CreationFailure.Recovery.help` says "then
  creates the review" for the switch-folder and rebase recoveries; New Task now offers both, so the
  wording names the sheet's own action.
- **modify** `app/Sources/AiTerm/Snapshots/SheetSnapshots.swift`: New Task step 1 in Existing and
  in the owner case.
- **modify** `docs/architecture.md` (TaskCreator's existing-branch path), `docs/keyboard.md`
  (Open in Task for tasks), `docs/design/ui-patterns.md` (New Task's branch choice).
- **modify** `docs/design/design-system.html`: once shipped, delete the proposal and sync the page
  to the Swift (`design-system` skill).

## Proof

- `TaskCreatorTests` / `WorktreesTests`: a local branch, an origin-only branch, behind
  (fast-forwarded), ahead (kept), diverged (refused), checked out elsewhere (refused), the
  project-folder recovery; the worktree is task-named and task-locked.
- `TaskWorkflowTests`: dispatch by mode.
- `TaskCreationModelTests`: mode switching keeps both branch texts, a ticket fills only the name in
  Existing, owner detection, the create label and destination, skills read from the owner's
  worktree; the recovery help names a task for New Task and a review for New Review.
- A launcher test after `ReviewInTaskTests`: an Existing task whose branch a task holds opens a tab
  in it and adds no row.
- `NewTaskSheet` `canAdvance` in Existing, with and without an owner.
- `scripts/snapshots.sh` captures before and after, compared with the proposal.
- Gate: `scripts/test.sh`; before merge a recent green full suite (`docs/workflow/project.md`).
- Run in the dev build (`scripts/run-dev.sh` replaces the live app, so the person starts it): an
  existing branch with no row, and one a task has checked out.

## To-dos

- [ ] Core: an existing-branch worktree for a task on the review's preparation, with its tests
- [ ] Workflow and launcher: dispatch by mode and open in the owning task, with tests
- [ ] Model: mode, owner lookup, label and destination, with tests
- [ ] Sheet: switch, copy and disabled owner state, and the snapshots
- [ ] Docs, then delete the proposal and sync the design system

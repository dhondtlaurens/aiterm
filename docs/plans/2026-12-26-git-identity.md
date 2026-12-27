# First commit without a Git identity

## Goal

Create Empty Commit in New Task works when Git has no name or no email for the project. AiTerm uses the one identity
it can be sure of, asks in the form when there is none, saves it in this repository's own config, and carries on: the
empty commit and the task creation follow in the same press, with the draft and prompt as they were.

Out of scope: identities in Settings, the global config, signing keys, rewriting commits, and repositories that
already have commits. `2026-10-31-initial-git.md` stands: Git never guesses an email, and the button is the consent to
commit.

## Approach

### Decided with the maintainer

- One clear match is used without another click; a message says which identity was used.
- The form's footer asks, where the error is now. It is drawn in the design page's Proposals tab against a card in the
  step and a separate dialog, and picked there before any Swift is written. The local file is reviewed in a browser;
  nothing is published.
- Picked on 26 Dec 2026: 1A, the question in the footer, and 2A, several found identities in one `Select` with "Another…"
  last, which opens the two fields. None is chosen beforehand.
- No "use for all my projects".
- Configured identities beat commit history, which is searched only when no project has a name configured for the
  known email. An old spelling in history would otherwise raise the question each time.

### Check

Git itself says what it would use, so environment values, `author.*`/`committer.*` and `includeIf` all count: `git var
GIT_AUTHOR_IDENT` and `GIT_COMMITTER_IDENT`, in the project folder, with `user.useConfigOnly=true`. Its answer is
read, never its exit status alone: an empty `user.email` succeeds as `Robin Example <>` and counts as missing.

When a role has no answer, each half is asked for by itself: the same command with a stand-in `user.name` (`-c`) shows
the email Git would use, and with a stand-in `user.email` the name. A half that is missing for the author or the
committer is missing. Reading `user.*` with `git config` would report a value set through the environment or
`author.*` as absent, and Git's stderr names only the first missing half, so neither is used. `EMAIL` does not count:
Git ignores it under `user.useConfigOnly`. When neither half answers, both stand-ins are tried together: Git accepting
them means both halves are missing, and Git still refusing means it could not be asked (a broken config, say), which
is a failure in its own words and never "missing".

If nothing is missing, the commit is made as today and nothing is looked up.

A repository that has any commit (`git rev-list --all -n 1`), such as an orphan checkout beside a history, is out of
scope: nothing is looked up, asked or saved, and a missing identity there is an error that names the missing value.

### Use or ask

The other AiTerm projects are read in their folders by the same check, author and committer both. Only a complete name
and email is an identity to use or suggest, but a value found alone still counts as a different one: a project with
nothing but a second email means there are two emails, and AiTerm asks. Emails and names are compared exactly.

- **Name missing, email known**: the only name configured with that email; with none configured, the only author name
  on commits in those projects with that email. A name configured beside another email is a suggestion in the form,
  never used unasked.
- **Email missing, name known**: used only when the projects hold one email and one name between them, and that name
  is the known one.
- **Both missing**: used only when the projects hold one email and one name between them.
- **Anything else asks**: two emails or two spellings always do. Known values are filled in and cannot be changed.
- A half set for only the author or only the committer, or set differently for the two, always asks: an identity filled
  in unasked could otherwise make one commit carry two people. The value that is there is shown and cannot be changed,
  because AiTerm never replaces one, so any other would leave the commit with both.
- An identity the form would refuse, such as an email without an @, is not offered, and still counts as a different one.
- History is searched for the known email alone, and an author with any other email is never offered. Two spellings
  found there for the known email are both offered.
- A project that cannot be read (a timeout, a Git error, another account's repository, a folder that is closed or does not answer) means asking, with a line naming it. One whose folder is
  gone, or holds no Git repository, is skipped: AiTerm takes such folders as projects, and Git would answer there from
  the global config.

### Save, commit, create

On the repository's lane: the branch and HEAD are checked as now, then the values are read again. If Git now has a
whole identity, it is used and nothing is written. If a value changed in another way since the choice was made, the
choice is made again on the new values, which may ask: a name chosen with one email is never saved beside another.
Only what is missing is written, with `git config --local`; Git is asked whether it now uses exactly that, for the author
and the committer; a failed write or check undoes our own writes, and says so when one could not be undone. Then the empty commit, and the create. A commit that fails after a good save leaves the identity saved: it is
right, and the retry finds it.

The toast "First commit made as Robin Example <robin@example.invalid>." stands in the sidebar for its usual 10
seconds, only when AiTerm filled something in. It is shown once the commit is made, so a create that then fails has
said it too, and it names the author Git recorded. When the commit fails after AiTerm saved an identity, the failure
says so ("Robin Example <robin@example.invalid> is saved for this project."), since the retry finds it set and has
nothing more to say.

A failed lookup or save shows its reason in the form and keeps the draft. While the form asks, the footer keeps its
rules: the button that commits stands where a fix stands and waits for a usable name and email, Create Task and ⌘↩
stay off, Back and ⎋ keep the draft and the question, and Cancel closes the draft as it always does, with nothing
saved or committed. A changed base branch drops the question, as it drops the fix today.

### Callers without a form

Operators and signals never make the first commit: they stop at `UnbornBranchError`. That error, and the one for a
commit refused for its identity, name exactly the missing value and its `git config` command. They never look up or
pick an identity.

## Files

- Create `app/Sources/AiTermCore/Git/Repository+Identity.swift`: the check, the reads in other projects, save and
  undo.
- Create `app/Sources/AiTermCore/Git/GitIdentityChoice.swift`: the pure rule, from what was read to use or ask.
- Modify `app/Sources/AiTermCore/Git/Repository+Initialization.swift`: takes an optional identity; typed missing
  values replace the search through stderr.
- Modify `app/Sources/AiTermCore/Git/Repository+Worktrees.swift`: the unborn error carries the missing values.
- Modify `app/Sources/AiTermCore/Tasks/TaskWorkflow.swift`: the lookup off the main actor, save and commit on the
  lane.
- Modify `app/Sources/AiTermCore/SerialThread.swift`: `ThreadWork` can stop waiting, for a project on a mount that has
  gone away; covered in `SerialThreadTests.swift`.
- Modify `app/Sources/AiTerm/TaskLauncher.swift`: hands over the other projects' folders and shows the toast.
- Create `app/Sources/AiTerm/IdentityEntry.swift`: the question as the form fills it in, and its words.
- Modify `app/Sources/AiTerm/CreationModel.swift`, `Views/CreationParts.swift`: the question's state, its fields and
  its button. New Review keeps its behaviour.
- Modify `app/Sources/AiTerm/Views/NewTaskSheet.swift`: hands the question to the footer's notices.
- Modify `app/Sources/AiTerm/Views/StepNavigation.swift`: a `FooterFix` can say it is not ready yet.
- Modify `app/Sources/AiTerm/Snapshots/SheetSnapshots.swift`: `task-initialization-identity.png` keeps its place and
  shows the question; the other states join the `initialization` group as hosted-only images. The plain set keeps its
  order, so `Snapshots.swift` and the order asserted in `SignalSnapshotTests` stay as they are. `DrawnForms.swift` gets
  the question in the whole form, at both drawn widths.
- Modify `docs/design/design-system.html` (the proposal, then the sync), `docs/design/ui-patterns.md`, and
  `app/Sources/AiTermUI/README.md` if a component is added.
- Tests: create `app/Tests/AiTermCoreTests/GitIdentityTests.swift` and `GitIdentityChoiceTests.swift`; modify
  `UnbornRepositoryTests.swift`, `app/Tests/AiTermTests/UnbornTaskCreationTests.swift` and `StepNavigationTests.swift`. Their
  repositories and isolated config come from a new `app/Tests/AiTermTestSupport/IdentityWorld.swift`.

## Proof

- Real repositories with an isolated home and config: only the name missing, only the email missing, both missing, one
  match, two emails, one email with two spellings of the name, a colleague's commits in the history, an identity from
  `includeIf`, a failed save, cancelling, a value set while the form asks, an unreadable project, and the error a
  caller without a form gets. Also one half from the environment or `author.*`/`committer.*`, an empty email, a second
  email with no name, an orphan checkout beside a history, a commit that fails after the save, a broken config here
  and in another project, a project folder without a repository, and an email set elsewhere while a whole identity was
  chosen, checking the resulting pair; an email set only for the author; two spellings in history, both offered, also past a
  `.mailmap`; and another account's repository. Each that asks, saves, commits or is refused in the new repository compares the index, staged and unstaged files, and the global config's
  bytes before and after.
- Model tests: the draft and prompt survive, one press finishes, nothing is written before the choice.
- Snapshots, judged in hosted captures because plain ones hide field text: name missing, email missing, both missing,
  several found with none chosen, one chosen and "Another…", an unreadable project, a failed save, a commit that failed after the save, and the narrowest pane.
- `scripts/test.sh` green. Agents never run the app: a live try is the maintainer's.

## To-dos

- [x] Draw the options in the Proposals tab and wait for the pick.
- [x] Check before committing; errors name exactly what is missing, for callers without a form too.
- [x] One clear match: look up, save, commit, create, toast.
- [x] Ask in the form: pick or type, then carry on; the snapshots.
- [x] Remove the shipped proposal, sync the design page and the docs, run the gate.

## Plan review

Three rounds with Codex (gpt-6.3-astra, high) and Antigravity (gemini-4-neon, high). Round one found six separate Important
gaps besides missing files in the list: values from the environment or one role read as absent, an empty email accepted, a
second email hidden by an incomplete identity, repositories with history, a saved identity never told after a failed commit,
and the snapshot order. Round two added the broken config, folders without a repository and a value set meanwhile. Round
three left Antigravity with no findings; Codex's last three (roles that differ, spellings in history, the picker's states in
the snapshots) are fixed above and were not reviewed again.

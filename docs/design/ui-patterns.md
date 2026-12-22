# App UI patterns

Patterns live in `app/Sources/AiTerm/Views/` and compose [AiTermUI primitives](../../app/Sources/AiTermUI/README.md).
Swift defines geometry and projections. This inventory explains reuse; the [Operator](../operators.md),
[keyboard](../keyboard.md) and [window](../windows.md) guides explain workflows.

## Sidebar

`SidebarRowContent` shares the avatar, title/badge column and trailing mark grid. `FoldOnTap` folds
only the label; `SidebarHeadingInset` owns its gutter. Project headers use `HeaderChevron`,
`HeaderTitle`, `ProviderIcon` and `AddMenu`. `RowPill` declares the surface. `TaskRowView` is used
in both sections. Its actions resolve the current task at invocation; its body reads
cached drawn facts. `TaskRowBadges` drops whole badges so only the branch truncates. Merged requests
show joined branches after their number. When that number is hidden, the glyph follows the host mark
or, on a shared GitLab badge showing an issue number, the issue number. An approved request wears an orange corner
check (`Palette.amber`) while threads remain open, green once all are resolved, including no threads.
A Jira ticket in Done keeps its green check. The status word appears centered above its badge
on hover and is included in the VoiceOver label.

Project task rows offer Move Up and Move Down in their context menu and VoiceOver actions. Each
moves one place within that project's task or review group; tasks stay above reviews, and terminals
stay above both. The order is saved. Movement is disabled at each group's edges, while the workspace
is locked, or while the target row is being removed or archived. Rows in the Operator's section have no
movement commands; Take Over returns them to their project's usual task or review group.

Project headings and dividers offer Move to Top, Move Up, Move Down and Move to Bottom (`RowCommand.moves`), in their
context menu and VoiceOver actions. They share one list: a step passes the neighbour, whichever it is, and Top and
Bottom are the ends of the whole list, so a project crosses dividers and a divider moves without the projects under it.
At an end, the two moves toward it grey; a locked workspace greys all four.

Both sections group tasks by project. The Operator's section draws its row, then each project holding a task it
runs, with only those tasks, under the divider the project has in Projects; a project or divider with nothing of
the Operator's is left out. Its project heading is the same `HeadingRow` on a derived id
(`OperatorSession.projectRowID`), so a project selected in one section is not selected in the other: no + and no
menu, though it wears the project's Jira badge where it sits under Projects, beside the trailing column, its click and Return fold it there alone (`AppState.operatorFolded`, apart from `Project.collapsed`). Its
`DividerRow` has no menu. A signal's priority is its place in its section's signals sheet (Move Up and Move Down in
a row's menu), project signals before Operator signals.

A project heading shows its state at rest. Under Projects, its SSH tunnels follow its name: an off tunnel is its name
alone in the tertiary ink, and every other state is a ring (connecting dashed, on green and boxed, failed amber). On
the right sit the folded counts, directly left of the Jira mark (its count off until Settings › Interface asks for
it), then the +. A narrow heading cuts its name first, down to its first few characters (`Size.headingNameMinimum`), then puts tunnels
behind `+n`.

Restoring an archived row keeps the existing date-based insertion rule, so it may return at the
top of a manually reordered group. Existing rows keep their chosen relative order; the archived
row's previous manual position is not remembered.

`SectionHeading` draws PROJECTS and OPERATOR; OPERATOR shows global pause, offers New Signal… in its + menu and
Pause Operator / Resume Operator in its context menu; PROJECTS' + offers Add Project… and Add Divider…, then a separator and New Signal….
Left of each +, while the section has a signal, `SectionSignalsButton` draws the signals glyph and the section's
count in the +'s ink, `Palette.amber` while a source fails or an item is skipped (its help names the first), and
opens that section's signals sheet. `SignalOperatorRow` is the active workload’s chat row,
waiting count, errors and window recovery. `HeadingRow` draws project headings in either section;
its `HeadingValue` contains only the heading's drawn facts, folded counts (finished tasks apart, in the
green chip) and tooltip. Folded, OPERATOR draws the Operator's own chip (`OperatorChip`: its most urgent state as a
`TaskRowMark`, needs you, paused, working, waiting, idle, and its workload's count) and the finished chip; PROJECTS
its per-status counts. Each chip opens the section at the row it stands for (`ChipTarget`).
`SignalSidebar` groups existing task rows; Take Over returns the same row to its project.

Signal tasks use the same two-line task row as ordinary tasks: title, badges and branch, with the
same avatar and status grid. The Operator adds no third line to a row and never replaces task badges.
`OperatorBadge` on the Operator’s own row describes its current action, every word in the surface’s
secondary ink; only needs-you stands out, in the attention chip. One view, `DecodeWordsView`, draws
the words whatever they say, in a line that spans the row so a change never resizes it, and its layer
never animates on its own. It morphs only when the words change, from the words standing to the new
ones over 0.5 seconds: the new words settle from the left behind a short band of glyphs in each
character’s case, the old words standing past it, then it stops. The first words a caption is given
stand as they are, so the line always runs from words to words and is never empty.
`OperatorActivityTracker` assigns a new identity to every start, result, failure and return to
watching; `OperatorActivityCaption` keeps a quick completed action readable for one second (its
result carries the same words, so nothing moves) before returning to the current status; a new event
replaces it immediately, and a caption that has just appeared (its section unfolded) shows the
current words without replaying an action that already ended.
The status mark always reflects current work. The title counts the workload (“Running 3 tasks”, “Running 1 task” or “No tasks”) rather than repeating the heading, and never decodes. Reduce Motion swaps; snapshots remain still.

The Operator shows what it runs with one status line down the status column (`StatusLineSegment`), from its own
mark through the mark of each task it runs, in `Palette.statusLine`, ending at the last. Each row draws its own
piece behind its trailing slot, reaching half the list's gap to its row's edge, so neighbours meet without either
drawing into the other; it stops `Space.base` from a mark's centre (3 pt clear of the ring). A divider and an open
project heading are passed through, a finished task's mark is passed around, and a folded project's heading takes a
`Size.statusStop` stop in the line's ink. An exchange dots its stretch, from the Operator's mark to its task's (or
the stop), in `text`: marching down while the Operator acts, up once for `Motion.pulse` when the task wakes it, at
`Motion.march`; a question holds it `amber`, solid and still. A wake shows over an act and an act over a question,
and the stop takes the stretch's ink. Only the text ink moves; status marks stay as they are. The march is a Core
Animation dash phase anchored to media time and to each stroke's y in the list's document, so every row's dots line
up and march in step without a `body` per frame; Reduce Motion and snapshots hold them still. A piece lives in a
`PerRow` cell its leaf reads, so an exchange redraws no row body. The `List` clips each row view, so hosted captures,
not the stacked snapshots, prove the seams (`StatusLineSeamTests`).

A task a signal started wears the signals disc on its first avatar mark's corner (`AvatarGroupView`), a
`SymbolMark` of the signals glyph at `Size.cornerBadge`, as a badge wears its corner check; the column keeps its
width. Resting on the disc opens `SignalCardView` through the same presenter and hover delays as the work card,
one card at a time, anchored after the avatar column: each signal that ran the task (earlier ones muted, a removed
one marked so) with when, a rule, and the work going on now beside the row's own mark, so it reads as a state rather
than another signal.

The dashed ring, turning once every six seconds, means waiting on something that moves by itself or on
someone: a turn's background work that wakes the agent again (`background`), or a driven task that waits
(`waiting`): its workers ended their turn and the Operator is to read it (`worker done · Operator to
review`), or its stage waits for its Done trigger, whose description (or query, when it has none) is the
line, or merge when ready waits on what the merge lacks (`waiting to merge · checks`). The line stays within
40 characters and the tooltip carries the whole sentence. The solid spinner
is only for a worker or the Operator at work now. A waiting task is never counted as working: a folded
section gives it its own chip, and neither Focus View nor the Dock badge counts it. Reduce Motion holds the
ring still.

A trailing mark is a ring for a state that can still move (`StatusMark`) and a filled disc for one that holds
(`SettledMark`): finished, the green check disc, and paused, the pause disc. Its attention variant is the orange
check on an approved request's badge while threads remain open, not a trailing task mark.
A finished task (`SignalTask.isFinished`) is past pausing; a done task with closeout outstanding is paused with the workload.

`TaskRowMarkView`, `StatusMark`, `SettledMark`, `StatusCountChips`, `AvatarGroupView`, `VendorMark`, `BranchLabelView`
and `QuietBadgeLine` share the status/agent/branch vocabulary. `BackgroundCardView` opens on the
trailing mark for a waiting reason, background jobs or both. On an amber ring, a connected
agent’s explanation has a **Needs input** heading and a line with its vendor mark. It can stand
alone. The active asking agent wins, then tab order. Driven tasks use the asking worker a click
would select. Helpers, missing checkouts and Operator-only questions supply no reason. The line
truncates at the end. Help and the row’s VoiceOver value include the full bounded text verbatim.
The reason never contributes to the job count or replaces a job in the spoken list.

The background section gives each line its mark `Space.inset` from its words, a
description in the system face with its first letter raised, a raw command as “Shell” and the command in a quiet mono
chip that cuts at its end. Display evidence does not
change persisted state or Operator readiness. Amber means the person needs to act.

The work card floats in a borderless nonactivating child panel owned by the sidebar. Its heading
stays fixed above at most five single-line job rows, with the jobs scrolling beyond that. When
a mixed card cannot fit both headings, the reason and one job, everything below **Needs input**
scrolls together. The panel
normally grows downward, fits inside the list viewport above the footer, and leaves row geometry
unchanged. Native descriptions use the system face; raw shell-command fallbacks use monospace.
The panel keeps hover tracking active while iTerm2 is key. Row and presenter share source
eligibility, including no card during task teardown, and the open card observes current projected
jobs and reason. A disconnect hides the reason and leaves any jobs in place. Empty/hidden/removed sources or scrolling the source mark
out of the viewport close it; layout-induced clip movement repositions an eligible card. A click
on the card invokes its source row’s activate action, and its context menu reuses that row’s
commands. The card’s jobs still scroll without activating the source. The card captures wheel
events within its bounds even when every job fits; move outside it to scroll the sidebar list.
Unhandled wheel events are not forwarded to the underlying list across the panel boundary.

`ToastView` and `Notice` share message hierarchy.
`SidebarFooterHost`/`SelectedRowSidebarFooter` scope telemetry to selection. `UsageRing`, `UsageLine`,
`ToneRing`, `MacMode` and `MacModeLine` keep readings neutral unless their own warning applies.

## One creation family

`SidebarSheet` resets native scale. `SheetLayout`, `SheetSubtitle`, `SheetFooter` and
`SheetPrimaryButton` own header/content/actions. Fixed steps retain one height; short one-step
sheets fit up to `Sheet.height`. The footer's primary action answers ⌘Return. Plain Return stays
with a field/list, except in a one-field `NameSheet`, where it presses the primary too. Escape closes
an open list before cancelling, and Cancel cancels.

`SteppedSheet` is the one frame of New Task, New Review and New Signal, configured with their
`Step`s: it owns the stepper, Cancel, Back and the primary button, the keys and dismissal. Escape
closes the step's open list, then cancels. `SheetStepper` ticks completed steps and names the
current one; completed steps are clickable and answer their command-number keys. Future steps
cannot be jumped to. New Task and New Review share their notices, failure recovery, closing summary
and loads (`CreationParts.swift`). `CreationClosingBlock` ends each creation sheet with the effect
of its current picks.

| Pattern | Decisions in order |
| --- | --- |
| `NewTaskSheet` | Task (ticket, name, New / Existing branch beside its base) → Agent → Prompt. An existing branch a task has checked out shows that task's name and base, disabled, and creates as Open in Task. |
| `NewReviewSheet` | Review (merge request, ticket, name, branch) → Agent → Prompt. |
| `SignalSheet` | Signal → Starts when → Agents (Agent on a project signal) → Prompt → Done when. Its kind is where it was made; the title says “New Operator signal” or “New project signal”. |
| `SignalTriggerStep`, `SignalMatchPreview` | A Start or Done trigger: Reads (Jira, GitLab, GitHub), Describe it with its Write button on the label row, the query, and on Start the complete-read preview. |
| `AgentsStep`, `AgentStep`, `ModelReasoningFields` | Agent/Model/Reasoning as selects; an Operator signal edits a list of permitted rows, a project signal one `AgentStep` row. |
| `SignalDoneStep` | The Done trigger (A query matches, or The Operator decides / You decide by kind), merge opt-in where offered, Then (Keep or Archive on a project signal), optional merged-branch deletion. |
| `ProjectSheet` | Folder, Jira project links and optional worktree import; explicit Add/Save. Edit keeps the folder read-only. |
| `NameSheet` | One confined group with the same chrome/closing block. |

Use `SegmentedControl` for two/three short alternatives, `Select` for a growing list, a native
checkbox for an independent boolean, `Input` for a short line and `PromptEditor` for prose, descriptions and queries.
`DescriptionToggle` consistently says which description gets added. `WorktreeIncludeToggle` keeps
its file-copy explanation. Optional fields end their label with “(optional)” and explain empty.

## Pickers and prompt editing

`ChipsPicker`, `DropdownList`, `PickerResultRow`, `PickChip` and `ChipFlow`
share results, navigation and overhang. A single picked ticket/request/branch
uses a chip in the field. `DropdownKeys` owns arrows/Return/Escape only while open.
`PickerClearButton` uses its tooltip as its accessibility label. The native selection seam stays
in `NativeRowHighlight`, the sidebar's overlay scroller in `OverlayScroller`.

`PromptStep` wraps `PromptEditor` in shared field chrome/help. The native text coordinator owns
caret-based completions; `CompletionPopup` alone observes popup movement. `/` discovers installed
skills, `@` reads a prepared file index. Preserve UTF-16 selection conversion, undo, plain-text
Finder paths and TextKit 1 caret geometry. `FrontToBackStack` keeps earlier dropdowns over later
fields and previews.

## Settings, archive and messages

`OperatorSettingsPane` composes Operator, `OracleGroup` and Steer the Operator. Role/help copy
explains behavior; only the Oracle's disabled fields fade, with their values kept. Instructions use
`PromptEditor`. `TabBar`/`TabShortcuts` own Settings' command-number navigation. `SettingsGroup`,
`SettingsSwitch`, `SettingsTone` and native controls remain the shared settings vocabulary.

`ListSheet` is the one list sheet: the title, a search field that keeps the keyboard, rows under optional group
headings (`SidebarHeading`), the empty and no-match lines, and the footer; ↑ ↓ move the highlight, ↩ opens the
highlighted row's gear menu below the gear with its first enabled item highlighted, ⌘⌫ asks the row's
Remove question, ⎋ clears a search then closes, a double-click runs the row's first command, ⌘↩ the footer's primary.
`ListSheetRow` is the task row's grid: the leading mark, the title over one `Size.chip` line, both cut at the end; an
optional caption ending the title line in `Typography.help` and the secondary ink, on one trailing edge for every row
(`CaptionedLine`: the title cuts first, the caption stays whole up to a third of the line and is cut in its middle
past it); an optional state column, a glyph centred on the row whose words rise in a trailing `HoverChip`; and the trailing column
with the row's menu behind `gearshape`, drawn as the headings' + (`AddMenu`). `ArchiveSheet`/`ArchiveRow` restore or
remove tasks, grouped by date (`ArchiveDate.group`), each row the sidebar's task row without a diff, which an archived
task does not keep, with its project as the caption; there are no broadcast records. `SignalsSheet`/`SignalsSheetRow` list one section's signals: the
source's mark, the name, the Start's description (or its query in the mono face), the state column (an issue in amber,
a schedule's clock, a switched-off signal's pause, the row faded); its menu (Edit Signal…, Switch Off/On, Move Up/Down,
Remove Signal…) behind the gear and as a context menu; no switch per row; New Signal… and Done in the footer. A source failing three reads in a row also raises `IssueBanner` with Open Signals and Settings…. `Notice` offers useful actions and one amber attention mark. `CheckChip`
and `CheckFailureDetails` show check status and failure details.

The [design reference](design-system.html) mirrors shipped components; Proposals holds only future
options. Add domain-independent primitives to AiTermUI only when existing compositions cannot
express the shared meaning. Keep app-shell composition here.

# Panes in the Fold design

## Goal

New Task is a pane beside the sidebar since 22 Dec 2026, but it is still the 560 pt sheet standing as a card
on empty ground: on a large window most of the pane is unused and dull. Every pane gets a layout made for its
whole window, and the same job looks and works the same everywhere in the app: today the agent, model and
reasoning are chosen through five different arrangements, and a prompt editor is put together in four places.

## Approach

Picked on the design-system page's Proposals tab (22 Dec 2026): design D, "Fold". The page draws every pane,
step and state live at 1536, 1080 and 608 pt, Settings, Backpack Mode, the animation and the draft rows; it was
the reference for anything visual this plan does not spell out. The proposal went once it was built: the drawings
are in this plan's own commit (`81f2d1df`), and the page shows the app's own screens instead.

This plan takes over from `2026-12-21-panes.md`:
- **Replaced:** its 3A, the 560 pt card on a plain ground, and the animated dot grid it left for later; and
  the look of 2A's draft row, which now has the stack as its mark, the typed name once there is one (the
  form's name in italic until then), and a Draft chip with the step: `Draft  Agent · 2 of 3`. Where a draft
  row stands and what it does are unchanged.
- **Kept, and binding here:** every rule about drafts, keys, focus, searches, late creates, edits per record
  and the list panes' selection.
- **Its open to-dos** for Review, Signal, Project, Archive, the Signals lists, Settings and Backpack Mode are
  done here, once, in the new layout.
- **Left there:** New Terminal, Rename and Add Divider as popovers, removing the sheet slot, and the question
  on Quit. Those forms only take the new shared parts here.

### The frame

- **One frame for all panes:** on the left a cover with the title, the steps and the stack; the current step
  in the middle; on the right a panel with what follows (matches, next runs, what will happen), only on steps
  that have it; the footer under the last two. The frame itself never moves between steps.
- **Widths:** cover 360 pt, right panel 340, a row's label 176. Under 1200 pt of window the cover is 300 and
  the panel 280. Under 961 the cover becomes a header with the steps in a line, and the panel goes under the
  step.
- **Narrowest:** 608 pt (`Sheet.paneWidth`). `Snap` allows frames down to 400; below 608 the pane scrolls
  sideways only. Up and down the frame is always exactly the window's height, so the footer stays put and the
  prompt can take the rest; today's `PaneView` scrolls both ways and stops doing so. Only the step's content
  and the right panel scroll.
- **The stack:** one sheet per step, lying on each other. Continue lifts the top sheet straight up and out
  while the ones below rise one place; Back is the exact reverse; a jump over several steps passes the ones
  between. It is driven by one position value, so an interrupted move carries on from where it is. Spring of
  0.5 s, damping 0.86. Reduce Motion swaps in place. The top sheet carries the step's symbol, or the mark of
  the chosen agent or source, which fades over 0.2 s when it changes. Nothing animates at rest or while the
  pane window is out of the way. It is decoration: hidden from VoiceOver, never the only place something is
  said.
- **Archive and the two Signals lists** use the same frame, with one-line rows in columns. Under 1200 pt they
  are today's two-line rows, with the branch and a signal's state in words, so no width leaves anything out.
  Tooltip, spoken value and row menu stay as they are.
- **Leaving a list:** Escape clears the search first; with none it closes the list, as Done and ⌘W do, and the
  row selected before is selected again as the arrow keys would: its window or draft shows, AiTerm keeps the
  keyboard and nothing is marked seen. Escape in a draft keeps the draft.
- **After a sheet** that still opens on the sidebar, the pane window brings back what it showed, a draft or a
  list.

### One part for each job

- **Agent, model, reasoning (`AgentPicker`):** a tile per agent the caller offers, the models as a list,
  reasoning as segments. The callers decide what is offered, as today: four agents in New Task, New Review and
  the Oracle, three in signals, two for the Operator, and no tiles on an agent's own Settings card. Four tiles
  stand two by two in a column under 800 pt. It stands in the open in the Agent step. Everywhere else it is
  behind one field that says the choice: signal agents, each agent's defaults, the Operator and the Oracle.
- **Behind a field** it is drawn by the frame, above its scrolling content and in the same window, so nothing
  cuts it off and the keyboard stays where it is (`PaneLayout` and Settings each host one). It opens below or
  above the field, whichever has more room, and is never taller than that room: the models scroll first, then
  the whole picker, and the keyboard's choice is scrolled into view. One is open at a time. Escape closes it
  before anything else, through the step's `closeList`; so does a click elsewhere.
- **Every list that opens from a field** in a pane uses that same layer and rule: branches, tickets, merge
  requests, Jira projects and the prompt's completions. Today they hang below their field and add nothing to
  what can be scrolled, so the last field of a short pane could hide its list behind the footer.
- **What a choice means stays with the callers:** what a missing, unverified or unavailable model says, and
  whether it can be saved.
- **Labelled field (`FormRow`):** label left, control right, explanation under the control at its width in
  `Typography.caption`. That size is for a form's own explanations: this row, `CheckRow` and the text in a
  Settings card. `HelpText` stays `Typography.help` everywhere else (sidebar rows, background cards, menus).
  The label column holds the label and at most one button. In a column under 640 pt the label goes above, its
  button at the label's end.
- **Prompt, description, query, instructions (`PromptField`):** one editor with its placeholder, completions
  and focus ring. As a step's only field it takes the height that is left.
- **Lists you add to (`EditableList`):** signal agents and SSH connections, one Add button and one × per line.
- **Checkboxes (`CheckRow`):** one row with an optional explanation, and the tooltip that lists the files
  `.worktreeinclude` selects. Settings keeps its switches.
- **What will happen (`CreationClosingBlock`):** always in the right panel; in a one-field form it stays last.
- Search fields, segments, pop-ups, branch fields and chips were already shared and stay.
- The old view goes in the same step that replaces its last use.

### One scale

- Every one-line control is `Size.control` (28) high: field, pop-up, segments, button, search, chips field,
  model row. Small buttons and menu rows are `Size.menuRow` (24), agent tiles `Size.row` (52).
- Corners: `Radius.chip` inside a control, `Radius.control` for a control or a row, `Radius.group` for a box,
  `Radius.panel` for what floats.
- These tokens exist. New are only the column widths and window thresholds above. The stack is drawn from
  colours `Palette` already has.
- Two things change app-wide to fit: a segmented track goes from `Radius.group` to `Radius.control` with
  `Radius.chip` segments, so it matches the field beside it; the closing block goes from `Radius.control` to
  `Radius.group`, as a box.

### Settings and Backpack Mode

Windows of their own, as the 21 Dec plan has them. Closing one, by its button or ⌘W, is Cancel: Settings puts
its opening size back, Backpack Mode stops its retries. Save and Done close without that. Zoom is off while
the Settings window is open and, as today, while any sheet is.

Beside other forms, two things a modal sheet made impossible must hold:
- **A pick in Settings is Settings' own until Save.** Settings and the signal form share one
  `HarnessSettingsModel`, whose preferences are both the saved defaults and what is picked but not saved. They
  are kept apart: Settings shows its picks, signals read the saved defaults, reading the agents again touches
  no pick, and Cancel drops them.
- **A late draft takes nothing.** Opening Settings or Backpack Mode counts as a sheet's opening does, also
  when closed again since: a New Task still being prepared adds its row without taking the keyboard. An
  Operator signal whose save ends after something else was chosen does not open the Operator section either.

Settings grows from 560 × 580 to 760 × 720, less on a short screen, so label and field fit side by side. Its
Interface tab keeps its layout, with explanations in the same 12 pt as the other tabs. Backpack Mode keeps its
width, so its labels stand above.

Out of scope: a change to the saved workspace format, new wording beyond the four labels the rows need (Files,
Worktrees, from, into), the Operator decision panel.

## Files

Create, in `app/Sources/AiTerm/Views/` unless said otherwise:
- `PaneLayout.swift`: the frame and its widths; `StepNavigation.swift`: moving between steps, and the footer;
  `PaneFacts.swift`: what follows from a step.
- `FieldList.swift`: the layer an open list is drawn in; `AgentField.swift`: the picker behind a field.
- `PaneForm.swift` and `PaneList.swift` in `app/Sources/AiTerm/`: what a draft and a list pane are to the coordinator.
- `PaneStack.swift`: the stack, drawn from a position, and the mark on its top sheet: the step symbols, the
  four agents, Jira, GitLab, GitHub and the clock. The agents' marks come from `VendorMark.swift`, the one
  view that may tell agents apart (`AgentBoundaryTests`); it gains the bare logo.
- `FormRow.swift` in `app/Sources/AiTermUI/`: the labelled row; `HelpText` moves here with `FormField`'s end.
- `AgentPicker.swift`, `PromptField.swift`, `EditableList.swift`, `CheckRow.swift`.
- `app/Sources/AiTerm/SettingsWindow.swift`, `app/Sources/AiTerm/BackpackWindow.swift`, and
  `app/Sources/AiTerm/FormWindow.swift`, the window both stand in: its size, and what closing it means.

Delete, each with its last use:
- `AgentsStep.swift`, `AgentStep.swift`, `PromptStep.swift`, `FormField.swift`, `FrontToBackStack.swift` (open lists are drawn above everything now), `ModelReasoningFields.swift` (its message about an unavailable model, which `SignalModel`
  also uses, moves to `AgentPicker`), `DescriptionToggle.swift`, `WorktreeIncludeToggle.swift` (its file list
  moves to `CheckRow`'s caller).
- `SteppedSheet.swift`: its navigation and footer move to `StepNavigation.swift`.
- In `SheetChrome.swift`: `SheetStepper`; in `ControlChrome.swift`:
  `cardChrome`; in `Metrics.swift`: the card's tokens.

Modify, by what they own:
- **Panes and rows:** `PaneCoordinator.swift`, `PaneWindow.swift` (drafts and list panes),
  `Views/PaneView.swift`, `Views/DraftRow.swift`, `RowFocus.swift` (a list pane is a selection),
  `SidebarProjection.swift` (a draft outside a project: at the top of a signal section, at the end of Projects),
  the sidebar views.
- **Opening a form:** `AiTermApp.swift` (menu actions, ⌘W, zoom), `AppController.swift`,
  `AppController+Signals.swift`, `AppController+Operators.swift`, `SheetKind.swift`, `SheetCoordinator.swift`.
- **New Review:** `TaskLauncher.swift` (`createReview` carries its draft through both launches, so a late one
  takes nothing), `ReviewCreationModel.swift` and `Views/CreationParts.swift` (its step, both searches and the
  ticket lookup live and end with the draft, and coming back starts no empty search; text typed only in the
  ticket field counts as edited, so discarding asks).
- **Signals:** `Operators/SignalModel.swift` (step, edited or not, projects read as it draws, the current
  switched-off state, and the "starts when you create it" count worked out from the items found, the current
  projects and what the signal has started since), `Operators/SignalOperatorController.swift` (saving an
  edited signal that was removed is refused, never added again). `Operators/SignalContext.swift` (saved
  defaults only) and `AppController+Signals.swift` (the query writer and the skills read the projects when
  they are used, not when the form opened).
- **Projects:** `ProjectActions.swift` (opens drafts; removal names open drafts and discards them),
  `ProjectSheetModel.swift` (its draft). A project has one Edit draft at a time, and nothing else writes its
  connections, so there is nothing to merge a save onto.
- **The forms:** `NewTaskSheet`, `NewReviewSheet`, `SignalSheet`, `SignalTriggerStep`, `SignalDoneStep`,
  `ProjectSheet`, `ListSheet`, `ArchiveSheet`, `SignalsSheet`,
  `SettingsView`, `HarnessSettingsPane`, `OperatorSettingsPane`, `BackpackSheet`, `NameSheet`.
  In a window of their own, Settings and Backpack Mode close through `FormClose`: `dismiss` does nothing
  there.
- **Lists from a field:** `Dropdown.swift` (its ground), `BranchInput.swift`, `ChipsPicker.swift`, `PromptEditor.swift`
  (its completion popup).
- **Settings' frame:** `SheetChrome.swift` (`SheetLayout` takes a width and hosts the same layer),
  `HarnessSettingsModel.swift` (picks apart from saved defaults), `InterfaceSettingsPane.swift`.
- **The scale:** `SegmentedControl.swift` (track and focus ring), `CreationClosingBlock.swift`,
  `Metrics.swift`.
- **Said to people:** `KeyboardSettingsPane.swift` (its "Sheets" group).
- **Snapshots:** `SheetSnapshots`, `SignalSnapshots`, `SettingsSnapshots`, `SignalSettingsSnapshots`,
  `SidebarSnapshots`, `SignalSidebarSnapshots`, `Snapshots`. A pane fills what it is given, so each of its
  snapshots names its size.
- **Docs:** `app/Sources/AiTermUI/README.md`, `docs/design/ui-patterns.md`, `docs/windows.md`,
  `docs/keyboard.md`, `docs/operators.md`, `docs/architecture.md`, `docs/state-machines.md`;
  `docs/plans/2026-12-21-panes.md` says which of its to-dos moved here; `docs/design/design-system.html`
  synced and the proposal removed.

## Proof

Tests, each failing without the change:
- **Agent picker:** with two, three and four agents offered, and with the agent fixed; models loading, none,
  the catalogue unreadable, the chosen model gone, the agent not installed. Each caller's saving rules are
  unchanged: those cases in `OperatorSettingsPaneTests`, `HarnessSettingsLayoutTests` and `SignalModelTests`
  keep what they assert, and read it from the picker instead of `ModelReasoningFields`. Arrow keys, focus back
  on the field, and the VoiceOver label with agent, model and reasoning.
- **Behind a field,** hosted: in Settings' scrolling content it is not cut off; with little room above and
  below, and a long PI catalogue, the last model and the last reasoning level can be reached by keyboard and
  by scrolling, and so can the sixth branch under the last field of a short, narrow pane; Escape closes the
  picker first and only then does what it does in that form.
- **Stack:** the sheets' places at rest, half way, back, interrupted, and over several steps; Reduce Motion
  goes straight to the end; no animation runs at rest or while the pane is out of the way.
- **Frame:** the layout chosen at 608, 960, 961, 1199 and 1200 pt; every control reachable at 400; title and
  footer in the same place on every step of a form, in a tall and in a short window; the prompt takes the
  height that is left. This replaces each form's cases in `SheetHeaderTests` and the fixed size in
  `SignalSnapshotTests`, as that form moves.
- **Lists:** at 1080 pt a failing, a skipping and a scheduled signal still say so in words, tooltip and spoken
  value, and an archived task still shows its branch.
- **Scale:** the drawn height and corner of every control from `Metrics`; a label on its control's own
  line, with at most one button under it; an explanation 12 pt in a form and 11 elsewhere.
- **No second version:** `DesignRulesTests` gains each deleted view's name in the step that deletes it; at the
  end, also a `PromptEditor` or a model `Select` outside its one part.
- **Drafts:** the 21 Dec plan's tests for each form, in the step that moves it. Among them: a review that
  finishes while the person is elsewhere takes nothing, in a new window and as a new tab; a half-typed ticket
  search survives leaving, and ⌘W asks when only that was typed; a signal removed or switched off meanwhile is
  neither recreated nor switched on; removing a project names its drafts.
- **Beside each other:** a default changed in Settings survives opening a signal draft and is saved, and no
  signal takes it before Save or after Cancel; an Operator signal's late save leaves the section shown alone;
  Write uses a project added since the form opened; a New Task being prepared takes nothing from Settings or
  Backpack Mode, open or closed again since; the count of what a signal starts follows a start and a changed
  project mapping without touching the query.
- **Windows:** the real menu's zoom items are off while Settings is open, and still while a sheet is; ⌘W and
  the close button cancel; Save closes and keeps what it saved.
- **Moved with their form,** keeping what they assert, since they host it at `Sheet.width`, close it through
  `dismiss` or name a type that goes. Forms: `NewReviewSheetTests`, `NewTaskSheetKeyboardTests`,
  `SteppedSheetTests` (navigation, keys, busy state and a failed create, on the frame),
  `WorktreeIncludeSheetTests`, `ModelReasoningFieldsTests`, `ProjectSheetPickerTests`,
  `CompletionPopupLayeringTests`, `PickerClearAccessibilityTests`, `PaneCoordinatorTests` (the draft row's
  step line). Lists: `ViewWorkBudgetTests` (rows drawn at first, in the new viewport),
  `RowAccessibilityTests`. Windows: `SheetDismissalTests`, `SettingsToggleLayoutTests`,
  `BadgeHelpLayoutTests`, `OperatorInstructionsPopupTests`, `KeyboardSettingsTests`,
  `BackpackControllerTests`. Two of their rules change on purpose: opening a second list closes the first
  (`NewTaskSheetKeyboardTests`), and Escape with no list open returns the keyboard to the
  sidebar and keeps the draft (`NewReviewSheetTests`).

Snapshots (`scripts/snapshots.sh`, hosted for field contents), before and after, read and compared: every step
at 1536, 1080 and 608 pt against the drawing, Settings' tabs, Backpack Mode, the draft rows, and the sheets
that only take the new parts.

Live, by the maintainer, since agents never run the app: the stack forward, back and interrupted; the picker
by keyboard; moving between a draft and a running task.

## Changed while building

- **Cancel:** Settings, Backpack Mode and the one-field forms have it at the leading edge too, as the panes do.
- **Backpack Mode:** its window grows with its content up to 720 pt. At 560 the last iPhone step was cut off.
- **Menu shadow:** it falls from the menu's ground alone. It was also cast by every control inside, which showed as
  smudges in the agent picker. The background cards, the timeline and the usage card share it, so they lose theirs.
- **The signal preview:** it lists up to twenty items rather than four, since it has a panel of its own. It counts and
  explains by asking what starts them (`SignalStarts` runs `MatchDecision`): a project signal's item in two projects,
  from a fork or in a task the Operator runs starts nothing, and neither does anything while the signal is switched
  off. Another account saved in Settings reads it again.
- **Accounts:** Settings now stands beside the open forms, so an account saved there reaches the searches of New Task,
  New Review and the project form at once.
- **Restoring from the Archive:** the list closes once the task is back. It closed on asking, so a refusal lost the
  search, against `docs/keyboard.md`.

## To-dos

Each step ends with the gate green and an app that works; its tests, snapshots and the files it owns above are
part of it. A shared part is made with the first form that needs it, and a form changes once, whole.

- [x] The scale: the segmented track's and the closing block's corners, with the test that measures controls.
- [x] The frame and the stack with New Task in them, and the draft row's new look: `FormRow`, the picker in
      the open, `PromptField`, `CheckRow` and the layer for lists from a field are made here. The card goes.
- [x] New Review as a draft in the frame.
- [x] The Archive and the two Signals lists together, since they share `ListSheet`, as panes without a row.
- [x] New and Edit Signal, for the Operator and for projects: the picker behind a field and `EditableList` are
      made here. The stepped sheet goes.
- [x] Add and Edit Project.
- [x] Settings as a window at its new size, with the picker in its cards.
- [x] Backpack Mode as a window.
- [x] The one-field forms (New Terminal, Rename, Add Divider) take the new row; `FormField` and what is left
      of the old views go, and the rule that keeps a second version out is complete.
- [x] Docs, the AiTermUI README and the design-system page synced; the proposal removed.

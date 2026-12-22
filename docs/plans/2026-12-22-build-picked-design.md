# Build the picked design

## Goal

The app looks like the drawings picked on 22 Dec 2026, rendered as they are drawn:

- the sidebar on one quiet grid;
- a task's Now, History and Timeline opening inside its row;
- every form, Settings and Backpack Mode included, in one frame with a dark header, raised cards and a footer.

The drawings are the reference for anything visual this plan does not spell out:
`2026-12-22-design-choices/picked/forms.html` (11 forms, 97 states, add `#<state>` to the address) and
`picked/sidebar-work.html` (16 states). Open them without `?mac`: that view imitates today's rendering. They are HTML; the Swift
follows their look through the design system's tokens, not their CSS.

## Approach

### Rendering as drawn

Measured on macOS 27.2 on a Retina display, app and drawing side by side:

- macOS thickens light text on dark ground. Registering `AppleFontSmoothing = 0` in the app's registration domain,
  before the first window, gives the drawing's weight: 0.97 to 1.02 times its ink, against 1.24 to 1.39 today. Nothing
  is written to disk, and a value the person set themselves still wins.
- `.listStyle(.sidebar)` insets rows 16 pt at each side and at the top; the footer uses `Space.inset`, 10. The footer's
  comment says they share an edge; they do not. A horizontal padding of −6 on the list gives 10. This was measured in a bare
  list: selection, drag and drop, the overlay scroller and the status line are checked with it here. The native top inset
  is taken off the same way in step 2: the list's first row stands 8 pt under the title bar, as drawn.
- The 11 pt monospaced face is 2.5% wider than drawn; a tracking of −0.17 pt on `Typography.mono` closes it.
- A web view was ruled out: it costs the native list, its keyboard and VoiceOver, and still would not match to the bit.

### Sidebar

- **Three distances.** 4 pt inside a group, 20 before a project after another's tasks and before a divider, 32 (new token
  `Space.part`) before a section. Two bare headings stand 4 apart, two sections 16, and a divider right under a section 4.
- **The distance is the row's own top padding,** so the status line's segment crosses it. The list's fixed 8 pt gap
  between rows goes. A row's distance depends on the row before it, so the projection decides it, as a value of the
  row; the view does not look at its neighbours.
- **One words edge.** A project's tile stands in the avatar column and its name where task titles start; its chevron in the gutter.
- **Bold means waiting.** A task that needs input or is done and unseen has a semibold title.
- **Headings** are three steps: section muted semibold, divider tertiary on its rule, project in the text ink with its + and
  chevron at rest in tertiary. Count chips keep a box only for needs input and done.
- **Footer** on the same grid: headings in the gutter, marks under the avatars, readings on the words edge and muted, so
  an amber one stands out; space instead of the rule between System and Usage.
- **Logos** follow Settings' Brand colours switch, as today (decided by the maintainer: the drawing shows it on, and its
  default stays off). The project tile keeps its own colours, as today.
- **The status line aims at the mark, not at the row's middle.** `StatusLineSegment` takes the row's height halved today; with
  a top distance, and later an open pane, the mark is no longer there. The row reports its mark's own centre, and the line runs
  from the row's top, through that, to its foot.
- **The list takes the small sidebar row size** whatever System Settings' Sidebar icon size says: at medium AppKit holds every
  row to 32 pt, taller than a heading's.
- Scaling (×1, ×1.15, ×1.3), the badge fits of a narrow row and what each row says to VoiceOver stay.

### Now, History and Timeline in the row

- **A click on the status mark opens it, in place; hover no longer does.** Opening moves the rows below, so a passing
  pointer must not. One row is open at a time. The mark again, Escape or its header scrolling out of
  view closes it, where the list then stands. The open row is not
  saved.
- Opening moves nothing in the row: avatar, title and status mark stay where they are, the title turns semibold, the branch gets a
  line of its own, the tabs start on the words edge.
- Near the footer the list scrolls just enough to show the pane. A pane taller than the list scrolls its content
  under its header and a pending question.
- History shows the latest stop first. Now shows a question for the person above everything else.
- **The pane's controls are their own.** `SelectableRow` puts one tap and one accessibility element on the whole row today. The mark,
  the tabs and what folds inside the pane take their own clicks and keys and are elements of their own beside the row's: using them on a row
  that is not selected neither selects it nor brings iTerm2 forward. A click on the row's header still does.
- What the card says, its counts, clocks and which tab it opens on stay (`BackgroundCard`, `TaskHistory`,
  `TaskTimeline` in Core are not touched). The row's VoiceOver keeps saying the work; the mark becomes a button with
  "Show activity" and "Close activity".
- What the presenter works out for the open card moves with it, into one resolver the row uses: a stale question dropped
  when iTerm2 or the checkout is gone, nothing while the row is being removed, and the task's timeline read for the open row alone.
  Without that timeline a card has no tabs. An idle task with only a history still opens, on History.
- The signal card still floats on hover over the signals disc, so the presenter stays, for that card alone.

### One frame for every form

- **Header** at least 124 pt high (140 with five steps), growing with a summary that wraps, in `Palette.sidebarFooter`: title, steps or tabs on its rule, the stack at the right, centred in
  the header, smaller beside five steps in a narrow window. **Cards** in `surfaceRaised` on one column of at most 880 pt. **Footer** on the same
  edges. It replaces the cover at the left and the full-height panel at the right.
- What follows from a step (matches, next runs, what will happen) is a card beside the fields from 961 pt of pane on
  (`Pane.columns`, as today), and under them below that, scrolling with them unless the prompt fills the height.
- **Unchanged and binding:** every rule about drafts, keys, focus, searches, late creates, edits per record and the lists'
  selection from `2026-12-21-panes.md` and `2026-12-22-fold-panes.md`; the stack's animation; `StepNavigation`; the
  one layer for lists that open from a field.
- **The Agent step** lists the current models and puts the older ones behind a count. Claude Code's cached catalogue marks
  them (`section`: `main` or `overflow`); `AgentModel` carries it, current unless said otherwise. A chosen older model stays in
  sight when the group is folded, and the arrow keys skip what is folded.
- **Settings and Backpack Mode are panes,** this week's windows of their own go. Settings is one for the app: ⌘, brings it back
  as it was left. Its four parts are tabs in the header, ⌘1 to ⌘4 as today, with one Save.
  - It has one identity for as long as it is open, clean or edited. What is staged in it moves out of the view's own state into one
    observable model, which says whether anything differs from what is saved. The sidebar row, Cancel, ⌘W and the row's Discard all ask
    that model at the moment they are used, never when the pane was made. Putting a value back makes it clean again.
  - With nothing changed it behaves as a list pane: leaving it closes nothing, Escape and Cancel close it.
  - With something changed it has a draft row at the top of the sidebar's Projects section ("Settings · unsaved changes"),
    so it cannot wait unseen. Cancel and ⌘W then ask before discarding, as for a draft. The sidebar size, which previews live, goes back on discard, and on Quit
    whether Settings is in front or hidden, as today; Quit asks nothing new.
  - Backpack Mode opens as a list pane. Closing it cancels a connect under way and leaves an active mode on, as today. A click on
    another row hides it while it connects; ⌘B and the View menu's item then bring it back instead of being ignored, so the connect
    can always be cancelled, and the lid rules keep running while it is hidden. The footer's Mac rows keep their menu alone.
- **New Terminal, Rename, Add Divider and Review Decisions** become panes in the frame. This replaces the popovers
  of `2026-12-21-panes.md`. The first three keep plain Return for their primary. On Cancel and on a
  confirm alike the pane closes and the row it came from is selected first; only then does New Terminal start, so the new terminal is still
  selected and brought forward unless the person chose something else meanwhile. They are not kept: choosing another row closes them, asking
  for one again starts afresh on its own target, and one whose target goes closes. Review Decisions keeps
  opening from its menu item, key and shield, and keeps its rule that nothing approves by default; however it is left (Not Now, Escape, ⌘W,
  another row) goes through the same dismissal as today, which voids an answer still on its way.
- **What opens late does not take over.** Settings waits for the Keychain and New Terminal can wait for git. If the person chose something
  else meanwhile, the pane is not brought in front: the selection is noted when it is asked for and checked when it is ready.
- **Rules from the drawing round:** a message with a fix puts the fix's button beside Cancel, on one line, and the primary stays
  dim until it is done; an Add button stands under its list, in the fields' column; every empty state is one component with
  a title and a line.

## Files

Modify, in `app/Sources/`:

- `AiTerm/AiTermApp.swift`: register the setting first; drop the two form windows.
- `AiTermUI/Metrics.swift`, `Palette.swift`: `Space.part`, mono tracking, `Pane`'s new measures; the old cover and panel widths go.
- `AiTerm/SidebarProjection.swift`, `SidebarRowValues.swift`: each row's distance to the row before it; a row for unsaved Settings.
- `AiTerm/Views/SidebarView.swift`, `SidebarRows.swift`, `SidebarRowLayout`'s file, `SidebarHeadings.swift`, `SidebarFooter.swift`,
  `StatusCountChips.swift`, `DraftRow.swift`, `DividerRow.swift`, `StatusLine.swift`: the grid.
- `AiTerm/Views/BackgroundCard.swift`, `TaskHistoryView.swift`, `TaskTimelineView.swift`: the pane's content in the row.
  `BackgroundCardPresenter.swift`: the signal card only.
- `AiTerm/Views/PaneLayout.swift`, `PaneStack.swift`, `ListSheet.swift`, `StepNavigation.swift`, `CreationParts.swift`,
  `CreationClosingBlock.swift`, `EditableList.swift`: the frame, every form that stands in it, and Add under its list.
- `AiTerm/PaneCoordinator.swift`, `PaneForm.swift`, `PaneList.swift`, `PaneWindow.swift`, `Views/PaneView.swift`, `SheetCoordinator.swift`,
  `AppController.swift`, `Operators/SignalOperatorController.swift`: Settings, Backpack Mode, the name forms and Review Decisions as
  panes, and every reader of the sheet slot and of the decision panel.
- `AiTerm/Views/SettingsView.swift` and its panes, `BackpackSheet.swift`, `NameSheet.swift`, `OperatorDecisionPanel.swift`.
- `AiTermCore/Agents/AgentModel.swift`, `Harnesses/ModelFiles.swift`, `AiTerm/Views/AgentPicker.swift`: current and older models.
- `AiTerm/Snapshots/`: fixtures with the drawings' content at the drawings' widths, the native list at every scale, an open row
  instead of a seeded hover, and a native capture that fails loudly instead of falling back when one was asked for.
- Tests that build what goes: `SheetFooterTests`, `SheetHeaderTests`, `SidebarSheetScaleTests`, `BackpackWindowTests`, `SettingsWindowTests`,
  `KeyboardSettingsTests`, `StatusCountChipsAccessibilityTests`, `RowAccessibilityTests`, `BadgeHelpLayoutTests`, `AlertPromptTests`,
  `OperatorUserDecisionJourneyTests`; for the row's pane `BackgroundCardPresentationTests` and `BackgroundCardTests`; for the sheet slot
  `FileMenuTests`, `InterfaceSizeTests`, `SidebarInteractionTests`, `AppControllerTests`, `ControllerRaceTests`, `SheetPreparationTests`. Each in the
  step that changes its subject, its cases kept where the behaviour is.
- `docs/design/ui-patterns.md`, `docs/operators.md`, `docs/windows.md` and `docs/state-machines.md` with the merge that changes what they say, `AiTermUI/README.md`, `docs/design/design-system.html`, `docs/desktop.png`, `docs/keyboard.md`, `docs/architecture.md`.

Create: a view for the row's open pane, one for an empty state, and a comparison script under `scripts/` that lays a macOS
capture over a drawing and reports what is more than 1 pt off.

Delete, each in the step that removes its last use: `FormWindow`, `SettingsWindow` and `BackpackWindow` (Settings' opening value moves), `SheetLayout`,
`SheetFooter`, `TabShortcuts`, `SidebarSheet` and the sheet slot, the decision panel's presenter, the jobs half of the
card presenter.

## Proof

- **Looks:** `scripts/compare-drawing.py` checks the drawn ink, the grounds under it (a card is 9 levels lighter than its surface) and the
  size of both pictures. Per step, `AITERM_SNAPSHOT_HOSTED=1 AITERM_SNAPSHOT_NATIVE_CAPTURE=1` captures with the drawing's content for one state per kind
  of layout, laid over the drawing. Anything more than 1 pt off is fixed or listed with its reason. `scripts/snapshots.sh` before
  and after, read by eye, for the sidebar at 360 and 420 pt times each scale (×1, ×1.15, ×1.3: the least width grows with it), against the drawing enlarged alike;
  for forms at 608, 960, 961, 1080 and 1500 pt, the Operator signal's long summary included at 608.
- **Rendering:** a hosted test that the text's ink drops with the setting, so a macOS release that ignores it is noticed.
- **Sidebar:** `SidebarRowGeometryTests` and `SidebarFooterGeometryTests` get the new edges; `StatusLineSeamTests` prove
  the line whole across 4 and 20 pt and ended before a section's 32, and meeting the ring of an open Operator task between two connected rows; `SidebarProjectionTests` the distance per pair of rows; redraw counts stay (`SidebarRowRedrawTests`).
- **The row's pane:** its tabs are there on a task with a history, idle ones included, and gone on a terminal; a lost connection drops the
  question and a removal closes it; a tall one closes once its header has scrolled away; opened by click and not by hover, one at a time, closed by Escape, by the mark and by scrolling away; the list scrolls
  to fit; on a row that is not selected the mark, a tab and a fold neither select it nor activate iTerm2, and VoiceOver reaches each; the row's selection, drag and menu still work; the signal card still opens.
- **Forms:** `PaneLayoutTests`, `PaneCoordinatorTests`, `PaneWindowTests`, `SettingsWindowTests` (as pane tests): unsaved Settings has a row, comes
  back as left, asks before discarding and puts the size back, and is clean again when a value is put back; a connecting Backpack Mode comes back with ⌘B
  after another row was chosen; a new terminal is selected after a slow create, and not when another row was chosen meanwhile; Settings and New Terminal that open late leave a row chosen meanwhile in front; Rename asked for on a second
  task renames that one; Quit puts the size back; Not Now, Escape and ⌘W each void a Review Decisions answer; Return, ⌘Return and Escape per form; Review Decisions approves nothing by default.
- **Models:** a catalogue fixture with both sections, one without, and an older model chosen.
- Contract goldens and the saved workspace format do not change.
- `scripts/test.sh` before every commit; a full green run before each merge. The live check is the maintainer's.

## To-dos

- [x] **1. Rendering:** the setting, the list's inset, the mono tracking, the comparison script.
- [x] **2. The sidebar on its grid**, with the README's rules for it.
- [ ] **3. Now, History and Timeline in the row**, with the shared empty state. Then a full test run and a merge: the sidebar ships first.
- [ ] **4a. The frame**, with every form and list that stands in the old one: they share it, so they move together.
- [ ] **4b. The rules from the drawing round** in those forms: fix button, Add buttons, empty states.
- [ ] **4c. Current and older models.**
- [ ] **5a. Settings as a pane;** its window goes.
- [ ] **5b. Backpack Mode as a pane;** `FormWindow` goes.
- [ ] **6a. New Terminal, Rename and Add Divider as panes;** the sheet slot, its layout and the tiling kept for a sheet
  (`SidebarTiling`, its notifications, `SidebarTilingTests`) go.
- [ ] **6b. Review Decisions as a pane;** its panel goes.
- [ ] **7. Clean up:** what nothing uses any more, the README, the design-system page, `docs/desktop.png`. Then a full test run and a merge.

## Not in this plan

Popovers for the small forms, a new default for Brand colours, and the question on Quit.

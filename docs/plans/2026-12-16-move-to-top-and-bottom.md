# Move projects and dividers to the top or bottom

Status: implemented on 2026-12-16.

## Context and goal

In a long sidebar, moving a project or divider to either end takes one Move Up or Move Down per row.
Add **Move to Top** and **Move to Bottom** to the menu of project headings and dividers. The order is
saved, as it is today.

## Approach

Grilling decided that Top and Bottom mean the ends of the whole Projects list, across dividers. A
project moved to the top lands above every divider and leaves its group; one moved to the bottom lands
under the last divider. A divider moves alone, without the projects under it. Both match what Move Up
and Move Down already do.

**Copy.** One menu group, in the order of the directions themselves:

| Menu item | Greyed when |
|---|---|
| Move to Top | the row is first |
| Move Up | the row is first |
| Move Down | the row is last |
| Move to Bottom | the row is last |

Title case like the other menu items ("Open in Finder"), and no "…" because each acts at once. All four
are always shown, and all four grey while the workspace is locked. VoiceOver speaks the same titles and
leaves out the greyed ones. In the Operator's section, project headings and dividers still have no menu.

**Model.** Sidebar items get their own move type with four cases (up, down, top, bottom). Tasks and
signals keep the two-case `MoveStep`, so neither has to handle a move it does not offer. Top and bottom
take the item out and put it back at the end; every other item keeps its relative order. The existing
`canMoveUp` and `canMoveDown` flags also answer for top and bottom, so rows carry no new data.

**Menu.** One shared builder makes the four commands for both rows, so titles, order and greying cannot
drift apart. Actions keep going through `ProjectActions.move(itemId:)`, which rechecks the lock and the
current position, so a stale menu does nothing.

**Unchanged.** Tasks, reviews and signals keep only Move Up and Move Down. There is no keyboard shortcut,
no change to the saved format (so no update script), no new visuals, and no scrolling to the moved row,
as with Move Up today. Selection and folds stay as they are.

## Files

All modified, none created.

- `app/Sources/AiTermCore/Models.swift`: the item move type; `canMove(id:)` and `move(id:)` take it.
- `app/Sources/AiTermCore/Sidebar/SidebarModel.swift`: `ProjectSection.canMove` and
  `DividerEntry.canMove` take it. The task row's stays on `MoveStep`.
- `app/Sources/AiTerm/ProjectActions.swift`: `move(itemId:)` takes it; its comment covers the ends.
- `app/Sources/AiTerm/Views/RowCommand.swift`: the shared builder for the four commands.
- `app/Sources/AiTerm/Views/SidebarHeadings.swift`, `app/Sources/AiTerm/Views/DividerRow.swift`: use it.
- `app/Tests/AiTermCoreTests/ModelsTests.swift`, `app/Tests/AiTermCoreTests/SidebarModelTests.swift`,
  `app/Tests/AiTermTests/AppControllerTests.swift`, `app/Tests/AiTermTests/RowAccessibilityTests.swift`:
  see Proof.
- `docs/keyboard.md`: the divider menu's list of commands, and the project heading's move commands.
- `docs/design/ui-patterns.md`: what the four moves do on project headings and dividers.

## Proof

Tests are written first, in the existing suites:

- **ModelsTests**: from the middle of a list with several projects and dividers, top and bottom land at
  the ends and leave the rest in order, for a project and for a divider. Refused: top on the first
  item, bottom on the last, either on a single item or an unknown id.
- **SidebarModelTests**: each row's answer for all four moves equals `AppState.canMove`.
- **ControllerProjectsTests** (in `AppControllerTests.swift`): the real menu command on a project heading and on a divider moves the row;
  the order survives a save and reload; tasks, terminals, folds and selection are unchanged; a retained
  command at the new edge and a locked workspace both do nothing.
- **RowAccessibilityTests**: titles, order, greying and spoken actions for both rows at each edge and
  while locked. The task expectations stay as they are, which proves tasks gained nothing.

Iterate with `scripts/test.sh swift -- --filter <Suite>`, then run the gate, `scripts/test.sh`. Snapshots
do not draw menus and nothing else visible changes, so the command tests are the evidence. The live look
at the menu is the maintainer's, because agents never run the app.

## To-dos

- [x] Add the item move type with top and bottom in the model and the rows' `canMove`, with their tests.
      `ProjectActions.move(itemId:)` and `DividerRow`'s move closure switch to it in the same step, or
      the app does not compile. The menus still show two commands and work.
- [x] Add the shared builder and use it in both menus, with the command, VoiceOver and persistence tests.
- [x] Update `docs/keyboard.md` and `docs/design/ui-patterns.md`, then run the gate.

## Plan review

One round, Antigravity (gemini-4-neon, high): one Important and one Minor finding, both fixed. The first
to-do left out two signature changes it needs to compile, and Proof named a file where the test filter
needs the suite's name. Nothing is open.

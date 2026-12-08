# Review Decisions… discoverability

## Goal

Make AiTerm's **Review Decisions…** panel visible and one click away whenever a native Operator
decision needs the person (`needsYou`, or `declined` and reconsiderable). Today the command exists
only in the `OPERATOR` heading's right-click menu while `userDecisions.reviewable` is non-empty, so
a person reading the Operator's iTerm2 chat cannot see that a decision is waiting or find the panel
without help.

## Approach

Surface native decisions on the `OPERATOR` heading, in its `+` menu, and in the macOS **View** menu
while keeping the right-click entry and keeping **Approve Once** exclusively inside
`OperatorDecisionPanel`.

Decided on the design-system Proposals tab (8 Dec 2026):

- **1A — `SectionDecisionsButton` on the `OPERATOR` heading:** icon + tabular count matching
  `SectionSignalsButton` (`checkmark.shield` + `Typography.chip.tabular`, `Size.slot` height),
  placed immediately left of `SectionSignalsButton` so the signals icon and `+` stay anchored.
  Omitted when nothing is reviewable. `Palette.amber` while any decision waits (`needsYou`
  excluding already-approved `available` receipts, so clicking **Approve Once** clears the amber
  state immediately), quiet `surface.secondaryInk` when only declined decisions remain. VoiceOver
  reads `"1 decision waiting"` / `"2 decisions waiting"` (or `"1 declined decision"`). One click
  calls `controller.reviewOperatorDecisions()`.
- **2A — Heading control only (no extra `SidebarBanner`):** because the Operator chat is an iTerm2
  window rather than a SwiftUI view, no inline chat banner exists. The `OPERATOR` heading is the
  first row of the scrolling sidebar list (open or folded); when scrolled past it, the menu bar
  shortcut (`⇧⌘D`) and macOS notification still open the panel directly. The maintainer chose 2A
  over a pinned `SidebarBanner` (2B) on the Proposals tab so incoming decisions do not shift the
  list down.
- **3A — Operator `+` menu, `View ▸ Review Decisions…` (`⇧⌘D`), and macOS `Help` menu:** keep the
  right-click context menu; add **Review Decisions…** as a second group in the Operator `+`
  (`AddMenu`) menu while `reviewable` is non-empty; add **View ▸ Review Decisions…** (`⇧⌘D`) in the
  Show group next to `Show Archive` and `Show Settings`, enabled via `validateMenuItem` while
  `controller.canReviewOperatorDecisions` holds (`canChangeWorkspace` and non-empty `reviewable`);
  and register a `Help` menu (`NSApp.helpMenu`) in `AiTermApp.buildMenu()` so macOS provides its
  native **Help ▸ Search** bar for menu items. Sync `KeyBindings.all`, `docs/keyboard.md`, and
  `KeyboardSettingsTests`.

No saved-workspace change. The Operator system prompt (`OperatorLaunch.brief`) and its contract
golden (`brief.md`, documented in `PROVENANCE.md`) are updated deliberately so the Operator points
the person to the visible decisions button, `+` menu, and `View ▸ Review Decisions…` (`⇧⌘D`).

## Files

- **modify** `app/Sources/AiTerm/SidebarProjection.swift`: project `waitingDecisions`,
  `declinedDecisions`, and `reviewableDecisions` onto `SectionFold` (reading `approvedDecisions`
  closure so `SectionHeading` keeps redraw isolation and clears amber immediately on Approve Once).
- **modify** `app/Sources/AiTerm/AppController.swift`, `app/Sources/AiTerm/AppController+Operators.swift`:
  wire `rows.approvedDecisions` to `signalController.userDecisions.available`; add
  `canReviewOperatorDecisions`.
- **modify** `app/Sources/AiTerm/Views/SidebarHeadings.swift`: add `SectionDecisionsButton`, place
  it left of `SectionSignalsButton` on the `OPERATOR` heading, expose `Review Decisions…` in the
  Operator `+` menu while reviewable, and keep the right-click context menu entry.
- **modify** `app/Sources/AiTerm/AiTermApp.swift`, `app/Sources/AiTerm/Views/KeyboardSettingsPane.swift`:
  add `View ▸ Review Decisions…` (`⇧⌘D`), `validateMenuItem`, the `Help` menu (`NSApp.helpMenu`)
  for macOS menu search, and the `KeyBindings.all` entry.
- **modify** `app/Sources/AiTermCore/Operators/Signals/OperatorLaunch.swift`,
  `app/Tests/AiTermCoreTests/Operators/Fixtures/operator-signals/brief.md`,
  `app/Tests/AiTermCoreTests/Operators/Fixtures/operator-signals/PROVENANCE.md`: update Operator
  guidance to match the new locations.
- **modify** `app/Sources/AiTerm/Snapshots/SignalSidebarSnapshots.swift`: add
  `signals-heading-decisions.png` showing open waiting, folded waiting, declined-only, and empty
  headings at standard and extra-large scales.
- **modify** `app/Tests/AiTermTests/RowAccessibilityTests.swift`,
  `app/Tests/AiTermTests/StatusCountChipsAccessibilityTests.swift`,
  `app/Tests/AiTermTests/KeyboardSettingsTests.swift`: tests for `SectionDecisionsButton`
  labels/appearance/disappearance/click-to-panel, `+` and context menu commands, `SectionFold`
  projection, and `View ▸ Review Decisions…` (`⇧⌘D`) validation.
- **modify** `app/Sources/AiTermUI/README.md`, `docs/operators.md`, `docs/keyboard.md`,
  `docs/design/design-system.html`: update docs and sync the design-system page (removing the
  shipped proposal from `#proposals`).
- **modify** `docs/workflow/verify.md`: agreed workflow-pitfall addition (per `AGENTS.md`) noting
  that agent shells in a non-foreground tty process group should start `scripts/test.sh` with
  `start_new_session=True` so `StatusLineShimTests`'s `zsh -f` subshell does not hit `SIGTTOU`.

## Proof

- `StatusCountChipsAccessibilityTests`: hosted transparent-window SwiftUI tests proving
  `SectionDecisionsButton` appears when a pending decision arrives, opens `OperatorDecisionPanel` on
  press, disappears immediately on Approve Once and withdrawal/consumption, and shows quiet state
  for declined-only decisions; VoiceOver labels and tooltips verified.
- `RowAccessibilityTests`: `SectionHeading.commands` and `SectionHeading.addCommands` across empty,
  pending, declined, and paused states; `SidebarProjection` counts.
- `KeyboardSettingsTests`: `View ▸ Review Decisions…` (`⇧⌘D`) menu position, `Help` menu
  registration (`NSApp.helpMenu`), shortcut uniqueness, `KeyBindings.all` parity, and
  `validateMenuItem` across empty, pending, declined, paused, and unloaded states.
- `SidebarRowRedrawTests` and `DesignRulesTests`: heading redraw isolation and token conformance.
- `SignalOperatorContractTests`: `OperatorLaunch.brief` matches updated `brief.md`.
- `scripts/snapshots.sh` before and after (`build/snapshots-before`, `build/snapshots-after`),
  comparing PNGs including `signals-heading-decisions.png`.
- Gate: `scripts/test.sh` (green).
- Live check (`scripts/run-dev.sh` belongs to the maintainer per `docs/workflow/verify.md`): trigger
  a native decision, see the amber badge appear on `OPERATOR`, click it (or press `⇧⌘D` / open `+`
  menu) to open `Review Decisions…`, approve or decline, and confirm the badge updates/disappears.

## To-dos

- [x] Project decision counts onto `SectionFold` and add `SectionDecisionsButton` on `OPERATOR` heading
- [x] Add `Review Decisions…` to Operator `+` menu and `View ▸ Review Decisions…` (`⇧⌘D`) + `KeyBindings`
- [x] Update Operator brief, contract golden, `PROVENANCE.md`, and docs
- [x] Add unit/hosted tests and `signals-heading-decisions.png` snapshot; compare before/after PNGs
- [x] Remove shipped proposal from `docs/design/design-system.html` and sync Components to Swift
- [x] Run `scripts/test.sh` gate until green

# Archive project caption and one-line badge descriptions

## Goal

An Archive row names its project after the branch, in help text on the detail line, so it starts
wherever the badges and the branch end: a different place on every row. Move it to the trailing end
of the title line (proposal “The project on an Archive row”, option A, picked 30 Nov 2026). In
Settings › Interface › Sidebar badges, every description takes one line at most; today Brand
colours' and Lines changed's wrap to two (proposal “One line per badge description”, picked).

## Approach

`ListSheetRow`, the one list sheet row, gains an optional `caption` (nil by default): a string drawn
at the trailing end of the title line, before the state column and the gear, in `Typography.help`
and the surface's secondary ink. The title cuts at its tail first, and the caption stays whole while
it takes at most a third of the title line; a longer caption (a project is named after its folder, of
any length) is cut in its middle to that third, so the title always keeps two thirds of the line. The
third is a ratio of the line's width, not a new `Metrics` value. `ArchiveRow`
passes the project name as the caption, and its detail line becomes the sidebar task row's: the
ticket and request badges, then the branch. The signals sheets pass none and do not change.

Settings gets shorter copy that fits the badge rows' description column at the Settings sheet's fixed
width (the sheet keeps Apple's sizes, so the width does not move with the sidebar size):

- Brand colours: “Each mark in its own colours, not its row’s ink”
- Lines changed: “On the VS Code badge, once a branch has changes”

Every badge row's description is held to one line, cut at its tail, with its whole text as the
tooltip, so a later copy edit truncates rather than wrapping. The Sidebar badges group's own help line
already fits and is unchanged.

Decided while planning: the caption is a generic slot on the shared row, not an Archive-only row, to
keep one list sheet pattern; grouping by project (B) and a leading project chip (C) were drawn and
not picked. The live design-system artifact is not republished from this work: the page is 3.5 MB and
publishing from a new session needs a full read first; the local HTML is the record.

## Files

- **Modify** `app/Sources/AiTerm/Views/ListSheet.swift`: `ListSheetRow.caption`, its layout on the
  title line and its doc comment; the caption is part of the row's combined accessibility element.
- **Modify** `app/Sources/AiTerm/Views/ArchiveSheet.swift`: `ArchiveRow` passes `entry.projectName` as
  the caption and drops the project from the detail line; doc comment updated.
- **Modify** `app/Sources/AiTerm/Views/InterfaceSettingsPane.swift`: the two help strings, and
  `badgeRow`'s description held to one line with its text as the tooltip.
- **Modify** `app/Sources/AiTermUI/README.md`: the `ListSheet…` row (the optional caption) and the
  `ArchiveSheet, ArchiveRow` row (project as the caption).
- **Modify** `docs/design/ui-patterns.md`: “Settings, archive and messages” describes `ListSheetRow`'s
  slots and the Archive row; add the caption and say where the project now sits.
- **Modify** `app/Sources/AiTerm/Snapshots/SheetSnapshots.swift`: one `ArchiveSnapshots` row with a
  title long enough to meet the caption, so the snapshots show the title cutting before a whole
  project, and one with a project name longer than a third of the line, so they show the caption
  cut in its middle.
- **Modify** `docs/design/design-system.html`: the Components rows for `ListSheet…` and `ArchiveRow`
  synced to the Swift. The two proposals were drawn and picked on the Proposals tab in the plan's
  commit and are removed again here, so the tab is back to “No open proposals.”
- **Modify** `app/Tests/AiTermTests/ArchiveRowTests.swift`, **create** hosted layout tests for the
  caption and the badge descriptions: see Proof.

## Proof

- `ArchiveRowTests`: the row's caption is the entry's project name. That the project left the detail
  line is shown by the snapshots, not by this test.
- `CaptionedLineTests`: the width split as a pure function, then a hosted test that lays out
  `CaptionedLine`, the layout `ListSheetRow` draws its captioned title line with, at a row's width with a title far longer than the
  line and a caption: the caption keeps its whole single-line width and ends on the same trailing edge
  as a row with a short title, and the title is the text that is cut. With a project name longer than
  a third of the line, the caption is cut to that third and the title keeps the rest.
- A hosted test opens the Interface tab through `SettingsView` at the Settings sheet's normal size
  (so `SheetLayout`'s margins apply), reads the width the description column is actually given, and
  checks that each of the five Sidebar badges descriptions fits it on one line uncut, in the worst
  case whatever the machine's scroller style: on a legacy-scroller machine the measured column has
  already lost the scroller's width and is used as it is; on an overlay machine it is reduced by
  `NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)` (narrowing the host does not
  narrow the column, since `SheetStack` keeps `Sheet.width`). The copy stays whole and is not merely
  truncated. Built as `BadgeHelpLayoutTests`, reading each column through a DEBUG-only environment
  recorder (as `rowBodyCounter` is). Found while building: with the real switch the column is 348 pt
  and the old Brand colours copy measured 331 pt, so this test guards the new copy but does not fail
  on the old one; the wrap shows in the snapshots, whose placeholder switch is wider. The one-line
  limit is what guarantees one line.
- Snapshots: `build/snapshots-before` is rendered from the base; `scripts/snapshots.sh
  build/snapshots-after` on the branch, then `archive.png`, `archive-search.png`,
  `archive-no-match.png`, the signals sheets and `settings-interface-full.png` read side by side: the
  project on one trailing edge, the long title cut before a whole project, the signals sheets
  unchanged, every badge description one line.
- Gate: `scripts/test.sh`.

## To-dos

- [x] `ListSheetRow.caption` and `ArchiveRow` using it, with the row and caption layout tests and the
      long-title fixture row; archive and signals snapshots compared.
- [x] Badge descriptions: the copy, the one-line limit and tooltip, with the hosted test; the Interface
      snapshot compared.
- [x] README inventory and `ui-patterns.md`, the shipped proposals removed from the design page and
      Components synced.
- [x] Gate green.

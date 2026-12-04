# A calmer project heading

## Goal

A project heading can carry the folded counts, a chip per SSH tunnel, the Jira badge with its count
and a +, each with a glyph of its own. A folded project with two tunnels off draws three rings in a
row, two of them the idle ring a task wears. At rest a heading should show its state and drop what
never changes while you work: off tunnels lose their ring, the Jira count goes, and the tunnels move
next to the name so the folded counts always stand just left of the Jira badge.

## Approach

**Decided with Laurens** on the design system's Proposals tab (4 Dec 2026, Proposal · Project
heading at rest): 1A with a green ring, 2A, 3B, 4A.

- **1A, a ring for every tunnel mark.** An off tunnel is its name alone, no mark, resting in
  `tertiary` ink: a new `Badge.Style.faint` (a quiet badge whose label rests in the surface's
  tertiary ink; hover wash as `.quiet`), drawn with the plain text initialiser. On is a boxed
  **green ring** (`Palette.green`, `RingGeometry.strokeWidth` at `Size.trailingGlyph`) in place of
  today's disc, so every remaining tunnel mark is a ring, as the README's "round status marks are
  rings" asks: connecting the background mark's dashed ring, failed the amber ring. One click still
  switches any of them; tooltips, VoiceOver labels and the context menu's checks are unchanged.
- **2A.** The "Jira project count" badge detail (`BadgeDetails.jiraProject`) defaults to off: in
  `BadgeDetails.init` and when `badgeDetail.jiraProject` was never written. The badge keeps its mark
  and menu; its tooltip lists the projects and its VoiceOver label keeps the count. Anyone who has
  saved badge settings before keeps their stored value (`saveBadgeDetails` writes every key), so
  their count stays until switched off in Settings › Interface.
- **3B.** The + is unchanged.
- **4A.** The tunnels (and their `+n` chip past three) follow the name, `Space.base` after it,
  inside the fold area as today, so a click between them still folds. The right holds only the
  folded counts, the Jira badge, then the + under Projects or the status line's slot in the
  Operator's section (which has no tunnels). Tunnels no longer line up from heading to heading:
  accepted in the pick.
- **Narrow headings: the name cuts first, down to a floor, then the tunnels fold behind `+n`.** A
  connection's name has no length limit and `Badge` keeps its intrinsic width. The name and its
  tunnels are a `ViewThatFits` (horizontal): the name at its floor beside three, two, one and no
  chips, each followed by `+n` for the rest, and last the name with no floor beside `+n` alone. The
  floor is `Size.headingNameMinimum` (48 pt, a new token: the first few characters and the
  ellipsis), or the name's own width when shorter (agreed with Laurens, 4 Dec), so a name stays
  readable before a tunnel folds; the last option lets a heading whose right side fills the row
  (every status chip, the Jira count on) cut its name past the floor and still fit. The counts, the
  Jira badge and the + always keep their width. A heading without tunnels draws its name as before.
  Known limit: add the finished chip as well, at ×1.15 and the narrowest sidebar, and `+1` alone takes
  the heading 3.5 pt past its row (measured with an empty name). Before, the tunnel's full chip stood
  in that place and went further, so it is left as it is rather than hiding an on tunnel.
- **A failed tunnel's hover chip stays inside the heading.** It starts at the chip's leading edge
  (`.leading`) rather than ending at its trailing edge, which next to the name would run off the
  sidebar's left; and it is capped at the width from the chip's leading edge to the heading's
  trailing edge, its text cut at the tail (the tooltip keeps ssh's reason whole, as today).
  `HoverChip` gains an optional `maxWidth`; `HeadingRow` measures, in its own coordinate space, its
  width and each tunnel chip's leading x (`onGeometryChange`) and hands the difference to the chip.
- **Out of scope:** the brand-colours default (stays off), the + (3B), the README picture. No saved
  workspace change, so no update script.

## Files

- **Modify** `app/Sources/AiTerm/Views/SidebarHeadings.swift`: `HeadingRow` draws
  `connectionParts(of:)` (the shown connections, then `+n`) after `HeaderTitle`, and
  `trailingParts(of:)` drops connections (counts, Jira, end); the tunnel group's `ViewThatFits`
  fallbacks; the measured room for a failure's hover chip. `ConnectionChip`: off as a `.faint` text
  badge, on as a boxed green ring, the failure's hover chip `.leading` and capped. Doc comments follow.
- **Modify** `app/Sources/AiTermUI/Badge.swift`: `Style.faint` and its `labelInk`/`fill`/padding,
  same geometry as `.quiet`.
- **Modify** `app/Sources/AiTermUI/Surface.swift`: `tertiaryInk` (`Palette.tertiary`, the accent's
  secondary ink on the accent).
- **Modify** `app/Sources/AiTermUI/Metrics.swift`: `Size.headingNameMinimum`, and
  `app/Tests/AiTermUITests/MetricsTests.swift` pins it; `HeaderTitle.minimumWidth` in
  `SidebarHeadings.swift` reads it, tested in `HeadingRowBadgeTests`.
- **Modify** `app/Sources/AiTermUI/HoverChip.swift`: an optional `maxWidth` that cuts the chip's
  text at the tail; `raisingHoverChip` documents `.leading`. `Badge` passes the cap through from its
  mark-led initialiser.
- **Modify** `app/Sources/AiTerm/Snapshots/SidebarSnapshots.swift`: a capture at
  `Size.sidebarMinWidth` of a heading with long tunnel names, open and folded with counts and Jira
  (`sidebar-ssh-narrow.png`). A hover chip cannot be posed there (`Badge` keeps its hover in private
  state), so the cap is proven by `HoverChipTests` and the measured room by reading the code.
- **Modify** `app/Sources/AiTermCore/Interface/InterfaceSettings.swift`: the `jiraProject` default.
- **Modify** `app/Tests/AiTermTests/HeadingRowBadgeTests.swift`: a project with tunnels draws none
  in the trailing parts; folded counts come directly before Jira; `connectionParts` keeps saved
  order with `+n` past three; the Operator's section draws none.
- **Modify** `app/Tests/AiTermCoreTests/InterfaceSettingsTests.swift`: the defaults, and that an
  unwritten `jiraProject` key reads as off while a written one is kept.
- **Modify or create** `AiTermUITests` cases: `.faint`'s label ink per surface, and its fill
  matching `.quiet`'s; a `HoverChip` with `maxWidth` and a long text measures no wider than the cap,
  and without one keeps its intrinsic width.
- **Modify** `app/Sources/AiTermUI/README.md` (`Badge`, `HeadingRow`, `Surface` lines),
  `docs/design/ui-patterns.md` (the heading's tunnels), and `docs/design/design-system.html`: delete
  the proposal and its `fs-` CSS, restore "No open proposals.", sync Foundations (the new size) and
  Components, and replace embedded captures that draw a project heading with fresh ones.
  Publishing is a separate yes. **Beyond the ticket:** the page's planning commit also removed a
  stray `</div>` in the usage-resets footer figure ("Codex holding none"), which had closed the
  Components panel and the page's column early, so the rest of Components showed on every tab.

## Proof

- The tests above pass; the new `connectionParts` cases cannot compile before the change.
- Gate: `scripts/test.sh` before each commit; before merging, `test-history.py require-full` or a
  plain `scripts/test.sh all` on a clean tree (`docs/workflow/project.md`).
- Visual: `scripts/snapshots.sh` before (taken into the scratchpad from this branch's base) and
  after. Expected: `sidebar-ssh-connections.png` changes (tunnels after the name, off without a
  ring, on as a green ring, counts beside Jira), and every sidebar capture with a Jira-linked
  heading loses its count, in both sections; `settings-interface-full.png` changes, its "Jira project
  count" switch now off; the new `sidebar-ssh-narrow.png` shows the name cut, tunnels behind `+n`
  and the counts, Jira and + whole. Sheets, other settings
  and footer-only captures stay byte-identical apart from the GitLab-artwork variance
  `docs/testing.md` notes.
- Live check, the maintainer's (`docs/workflow/verify.md`: agents never run the app): with
  `scripts/run-dev.sh`, a project holding several tunnels: switch one on and off, fail one (an
  unreachable host) and check its hover chip starts at the chip and stays inside the sidebar, at
  standard and extra large size.

## To-dos

- [x] `Badge.Style.faint` and `Surface.tertiaryInk`, with their test; gate green.
- [x] Tunnels after the name, counts beside Jira (`connectionParts`, `trailingParts`);
  `HeadingRowBadgeTests` updated; gate green.
- [x] Narrow headings: tunnels fold behind `+n` after the name has cut to its floor, and a full
  heading cuts past it; `sidebar-ssh-narrow.png` at the List's width; `aFullHeadingStillFitsTheNarrowestRow`.
- [x] `ConnectionChip`: off name-only, on green ring; failure's hover chip leading and capped
  (`HoverChip.maxWidth`, with its test).
- [x] Jira project count off by default; `InterfaceSettingsTests` updated; gate green.
- [x] Snapshots compared before and after; the live check handed to the maintainer.
- [x] README, `ui-patterns.md` and the design system page synced.
